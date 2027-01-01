import AsyncHTTPClient
import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import SimVCRCore
import Synchronization

/// Passes requests on to the real servers and keeps what came back.
public final class RecordingSession: TrafficSession {
  private struct State {
    var entries: [Entry] = []
    var isFinished = false
  }

  private struct Entry {
    let request: RecordedRequest
    var outcome: Interaction.Outcome?
    var task: Task<Void, Never>?
  }

  /// Requests to hosts that are not in `includeHosts`. They reach the server, but are not saved.
  public let excluded = HostTally()
  private let client: HTTPClient
  private let rules: Rules
  private let log: Log
  private let state = Mutex(State())

  public init(client: HTTPClient, rules: Rules, log: @escaping Log = { _ in }) {
    self.client = client
    self.rules = rules
    self.log = log
  }

  public func handle(_ request: RecordedRequest, host: String, response: ResponseWriter) {
    let handling = rules.handling(of: host)
    guard handling == .record else {
      if handling == .exclude { excluded.add(host) }
      Task { await forward(request, to: response, entry: nil) }
      return
    }
    state.withLock { state in
      guard !state.isFinished else { return response.abort() }
      // The place in the recording is taken now, so the order is that of the requests, not the responses.
      let entry = state.entries.count
      state.entries.append(Entry(request: request))
      state.entries[entry].task = Task { await forward(request, to: response, entry: entry) }
    }
  }

  /// Ends the test. Requests still running get `grace` to complete. After that they are saved as still open, with
  /// what arrived so far. That is how an endless stream ends.
  public func finish(grace: Duration = .seconds(5)) async -> [Interaction] {
    let tasks = state.withLock { state in
      state.isFinished = true
      return state.entries.compactMap(\.task)
    }
    let timeout = Task {
      try? await Task.sleep(for: grace)
      for task in tasks {
        task.cancel()
      }
    }
    for task in tasks {
      await task.value
    }
    timeout.cancel()
    let redactor = Redactor(rules: rules)
    return state.withLock { state in
      state.entries.map { entry in
        var request = entry.request
        request.headers = redactor.redact(request.headers)
        guard case var .response(response)? = entry.outcome else {
          return Interaction(request: request, outcome: entry.outcome ?? .pending)
        }
        response.headers = redactor.redact(response.headers)
        if let host = URLComponents(string: request.url)?.host, rules.usesPlaceholderImages(host: host),
           PlaceholderImage.applies(to: response)
        {
          response = PlaceholderImage.strip(response)
        }
        return Interaction(request: request, outcome: .response(response))
      }
    }
  }

  private func forward(_ request: RecordedRequest, to writer: ResponseWriter, entry: Int?) async {
    var outgoing = HTTPClientRequest(url: request.url)
    outgoing.method = HTTPMethod(rawValue: request.method)
    outgoing.headers = HTTPHeaders(Headers.forServer(request.headers).map { ($0.name, $0.value) })
    if !request.body.isEmpty { outgoing.body = .bytes(ByteBuffer(bytes: request.body)) }

    var received: RecordedResponse?
    var sent: EventLoopFuture<Void>?
    do {
      let response = try await client.execute(outgoing, timeout: .hours(1))
      let headers = Headers.forApp(response.headers.map { Header($0.name, $0.value) })
      received = RecordedResponse(status: Int(response.status.code), headers: headers)
      writer.head(status: Int(response.status.code), headers: headers)
      for try await chunk in response.body {
        let data = Data(chunk.readableBytesView)
        received?.body.append(data)
        sent = writer.body(data)
      }
      writer.end()
    } catch {
      let testEnded = Task.isCancelled
      writer.abort(after: sent)
      if entry != nil, !testEnded { log("\(request.method) \(request.url) failed: \(error)") }
      if received == nil { return save(testEnded ? .pending : .failure("\(error)"), at: entry) }
      received?.ending = testEnded ? .open : .broken
    }
    if let received { save(.response(received), at: entry) }
  }

  private func save(_ outcome: Interaction.Outcome, at entry: Int?) {
    guard let entry else { return }
    state.withLock { $0.entries[entry].outcome = outcome }
  }
}

public enum UpstreamClient {
  /// The client that talks to the real servers. `extraCertificates` is a PEM file with more trusted roots and
  /// `hosts` maps names to addresses, like `/etc/hosts`.
  public static func make(extraCertificates: String? = nil, hosts: [String: String] = [:]) -> HTTPClient {
    var configuration = HTTPClient.Configuration(redirectConfiguration: .disallow)
    configuration.decompression = .disabled
    configuration.dnsOverride = hosts
    configuration.connectionPool.concurrentHTTP1ConnectionsPerHostSoftLimit = 64
    // The app must see a refused connection at once, not after ten seconds of retries.
    configuration.connectionPool.retryConnectionEstablishment = false
    if let extraCertificates {
      var tls = configuration.tlsConfiguration ?? .makeClientConfiguration()
      tls.additionalTrustRoots = [.file(extraCertificates)]
      configuration.tlsConfiguration = tls
    }
    // Sockets, not Network.framework: that waits for a refused connection to recover instead of failing.
    return HTTPClient(
      eventLoopGroupProvider: .shared(MultiThreadedEventLoopGroup.singleton), configuration: configuration
    )
  }
}
