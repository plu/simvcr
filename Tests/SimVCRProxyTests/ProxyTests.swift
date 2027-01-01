import AsyncHTTPClient
import Foundation
import NIOHTTP1
import NIOPosix
import SimVCRCore
@testable import SimVCRProxy
import Synchronization
import Testing

struct ProxyTests {
  @Test func `a recording replays in order with the server gone`() async throws {
    let fixture = try await Fixture { request, response, index in
      response.send(status: 200, body: Data("\(request.method) \(index)".utf8))
    }
    let url = fixture.url + "/users"
    func scenario(_ app: HTTPClient) async throws -> [String] {
      try await [
        app.send(url).body, app.send(url, .POST, body: "a").body,
        app.send(url).body, app.send(url, .POST, body: "b").body,
      ]
    }
    var recorded: [String] = []
    let recording = try await fixture.record { recorded = try await scenario($0) }
    #expect(recorded == ["GET 0", "POST 1", "GET 2", "POST 3"])
    await fixture.upstream.stop()

    let session = ReplaySession(recording: recording, rules: Rules())
    let replayed = try await fixture.withApp(session) { try await scenario($0) }
    #expect(replayed == recorded)
    #expect(session.player.unmatched.isEmpty)
    #expect(session.player.unused.isEmpty)
    #expect(fixture.seen.all.count == 4)
    await fixture.cleanUp()
  }

  @Test func `a miss answers 599 and never reaches the network`() async throws {
    let fixture = try await Fixture { _, response, _ in response.send(status: 200) }
    let session = ReplaySession(recording: Recording(test: "T/t", interactions: []), rules: Rules())
    let reply = try await fixture.withApp(session) { try await $0.send(fixture.url + "/x") }
    #expect(reply.status == 599)
    #expect(reply.body.contains("never recorded"))
    #expect(session.player.unmatched.map(\.url) == [fixture.url + "/x"])
    #expect(fixture.seen.all.isEmpty)
    await fixture.cleanUp()
  }

  @Test func `status, repeated headers and redirects are kept, and caching is off`() async throws {
    let fixture = try await Fixture { _, response, _ in
      response.send(status: 302, headers: [
        Header("Location", "/next"), Header("Set-Cookie", "a=1; Path=/"), Header("Set-Cookie", "b=2"),
        Header("Cache-Control", "max-age=60"), Header("ETag", "\"1\""),
      ])
    }
    let recording = try await fixture.record { app in
      let live = try await app.send(fixture.url, headers: ["If-None-Match": "\"1\"", "Authorization": "secret"])
      #expect(live.headers["Set-Cookie"] == ["a=1; Path=/", "b=2"])
      #expect(live.headers["Cache-Control"] == ["no-store"])
    }
    let sent = try #require(fixture.seen.all.first)
    #expect(sent.headers.first(named: "If-None-Match") == nil)
    #expect(sent.headers.first(named: "Authorization") == "secret")
    #expect(recording.interactions.first?.request.headers.first(named: "Authorization") == "REDACTED")

    let session = ReplaySession(recording: recording, rules: Rules())
    let reply = try await fixture.withApp(session) { try await $0.send(fixture.url) }
    #expect(reply.status == 302)
    #expect(reply.headers["Location"] == ["/next"])
    #expect(reply.headers["Set-Cookie"] == ["a=REDACTED; Path=/", "b=REDACTED"])
    await fixture.cleanUp()
  }

  @Test func `HEAD and 204 replay without hanging`() async throws {
    let fixture = try await Fixture { request, response, _ in
      if request.method == "HEAD" {
        response.send(status: 200, headers: [Header("Content-Length", "123")])
      } else {
        response.send(status: 204)
      }
    }
    func scenario(_ app: HTTPClient) async throws {
      let head = try await app.send(fixture.url, .HEAD)
      #expect(head.headers["Content-Length"] == ["123"])
      let delete = try await app.send(fixture.url, .DELETE)
      #expect(delete.status == 204)
    }
    let recording = try await fixture.record { try await scenario($0) }
    try await fixture.withApp(ReplaySession(recording: recording, rules: Rules())) { try await scenario($0) }
    await fixture.cleanUp()
  }

  @Test func `a failed connection replays as a failure`() async throws {
    let fixture = try await Fixture { _, response, _ in response.send(status: 200) }
    await fixture.upstream.stop()
    let recording = try await fixture.record { app in
      await #expect(throws: (any Error).self) { try await app.send(fixture.url) }
    }
    guard case .failure = recording.interactions.first?.outcome else {
      Issue.record("Expected a failure, got \(recording.interactions)")
      return
    }
    let session = ReplaySession(recording: recording, rules: Rules())
    try await fixture.withApp(session) { app in
      await #expect(throws: (any Error).self) { try await app.send(fixture.url) }
    }
    #expect(session.player.unused.isEmpty)
    await fixture.cleanUp()
  }

  @Test(.timeLimit(.minutes(1))) func `an endless stream arrives live and is saved as far as it came`() async throws {
    let fixture = try await Fixture { _, response, _ in
      response.head(status: 200, headers: [Header("Content-Type", "text/event-stream")])
      response.body(Data("data: 1\n\n".utf8))
    }
    let start = ContinuousClock.now
    let recording = try await fixture.record { app in
      let response = try await app.execute(HTTPClientRequest(url: fixture.url), timeout: .seconds(5))
      for try await chunk in response.body {
        #expect(String(buffer: chunk) == "data: 1\n\n")
        #expect(ContinuousClock.now - start < .seconds(1), "arrived late")
        break
      }
    }
    guard case let .response(response) = recording.interactions.first?.outcome else {
      Issue.record("Expected a response")
      return
    }
    #expect(response.body == Data("data: 1\n\n".utf8))
    #expect(response.ending == .open)

    // Replay must not end it either: event streams connect again when they end.
    try await fixture.withApp(ReplaySession(recording: recording, rules: Rules())) { app in
      let received = Mutex("")
      let hasEnded = Mutex(false)
      let reader = Task {
        let response = try await app.execute(HTTPClientRequest(url: fixture.url), timeout: .seconds(5))
        for try await chunk in response.body {
          received.withLock { $0 += String(buffer: chunk) }
        }
        hasEnded.withLock { $0 = true }
      }
      try await Task.sleep(for: .milliseconds(500))
      #expect(received.withLock { $0 } == "data: 1\n\n")
      #expect(!hasEnded.withLock { $0 })
      reader.cancel()
      _ = await reader.result
    }
    await fixture.cleanUp()
  }

  @Test(.timeLimit(.minutes(1))) func `a request without an answer gets none on replay`() async throws {
    let fixture = try await Fixture { _, _, _ in }
    func scenario(_ app: HTTPClient) async {
      let error = await #expect(throws: HTTPClientError.self) {
        try await app.execute(HTTPClientRequest(url: fixture.url), timeout: .milliseconds(300))
      }
      #expect(error == .deadlineExceeded)
    }
    let recording = try await fixture.record { await scenario($0) }
    #expect(recording.interactions.map(\.outcome) == [.pending])
    let session = ReplaySession(recording: recording, rules: Rules())
    try await fixture.withApp(session) { await scenario($0) }
    #expect(session.player.unmatched.isEmpty)
    await fixture.cleanUp()
  }

  @Test(arguments: [true, false]) func `a response that broke off breaks off on replay`(hasLength: Bool) async throws {
    let part = Data(repeating: 7, count: 1_000_000)
    let fixture = try await Fixture { _, response, _ in
      response.head(status: 200, headers: hasLength ? [Header("Content-Length", "2000000")] : [])
      response.abort(after: response.body(part))
    }
    func scenario(_ app: HTTPClient) async throws {
      let response = try await app.execute(HTTPClientRequest(url: fixture.url), timeout: .seconds(10))
      var received = 0
      await #expect(throws: (any Error).self) {
        for try await chunk in response.body {
          received += chunk.readableBytes
        }
      }
      #expect(received == part.count)
    }
    let recording = try await fixture.record { try await scenario($0) }
    guard case let .response(response) = recording.interactions.first?.outcome else {
      Issue.record("Expected a response")
      return
    }
    #expect(response.ending == .broken)
    try await fixture.withApp(ReplaySession(recording: recording, rules: Rules())) { try await scenario($0) }
    await fixture.cleanUp()
  }

  @Test func `the default port is left out of the URL`() async throws {
    let fixture = try await Fixture { _, response, _ in response.send(status: 200) }
    let session = ReplaySession(recording: Recording(test: "T/t", interactions: []), rules: Rules())
    try await fixture.withApp(session) { app in
      _ = try await app.send("https://api.test/x")
    }
    #expect(session.player.unmatched.map(\.url) == ["https://api.test/x"])
    await fixture.cleanUp()
  }

  @Test func `ignored hosts work while recording but are not saved`() async throws {
    let fixture = try await Fixture { _, response, _ in response.send(status: 200) }
    let recording = try await fixture.record(rules: Rules(ignoreHosts: ["api.test"])) { app in
      let reply = try await app.send(fixture.url)
      #expect(reply.status == 200)
    }
    #expect(recording.interactions.isEmpty)
    await fixture.cleanUp()
  }

  @Test func `an app that rejects the certificate is reported once`() async throws {
    let fixture = try await Fixture { _, response, _ in response.send(status: 200) }
    let messages = Mutex<[String]>([])
    let proxy = ProxyServer(authority: fixture.proxyAuthority) { message in messages.withLock { $0.append(message) } }
    var configuration = HTTPClient.Configuration()
    configuration.connectionPool.retryConnectionEstablishment = false
    configuration.proxy = try await .server(host: "127.0.0.1", port: proxy.start())
    let pinning = HTTPClient(
      eventLoopGroupProvider: .shared(MultiThreadedEventLoopGroup.singleton), configuration: configuration
    )
    for _ in 0 ..< 2 {
      await #expect(throws: (any Error).self) { try await pinning.send(fixture.url) }
    }
    try await pinning.shutdown()
    await proxy.stop()
    let reported = messages.withLock { $0 }
    #expect(reported.count == 1)
    #expect(reported.first?.contains(fixture.url) == true)
    await fixture.cleanUp()
  }

  @Test func `the certificate key is private and is reused`() async throws {
    let fixture = try await Fixture { _, response, _ in response.send(status: 200) }
    let directory = fixture.directory.appending(path: "proxy")
    let key = directory.appending(path: "ca.key").path
    let permissions = try FileManager.default.attributesOfItem(atPath: key)[.posixPermissions] as? Int
    #expect(permissions == 0o600)
    let before = try Data(contentsOf: fixture.proxyAuthority.certificateFile)
    _ = try CertificateAuthority(directory: directory)
    let after = try Data(contentsOf: fixture.proxyAuthority.certificateFile)
    #expect(after == before)
    await fixture.cleanUp()
  }

  @Test func `authorities created at the same time are the same`() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "simvcr-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let keys = Mutex<[Data]>([])
    DispatchQueue.concurrentPerform(iterations: 8) { _ in
      guard let authority = try? CertificateAuthority(directory: directory) else { return }
      keys.withLock { $0.append(authority.publicKey) }
    }
    let saved = try CertificateAuthority(directory: directory).publicKey
    #expect(keys.withLock { $0 } == Array(repeating: saved, count: 8))
  }
}
