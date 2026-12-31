import AsyncHTTPClient
import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import SimVCRCore
@testable import SimVCRProxy
import Synchronization

/// A local HTTPS server that plays the internet, and folders to work in.
final class Fixture: Sendable {
  let directory = FileManager.default.temporaryDirectory.appending(path: "simvcr-\(UUID().uuidString)")
  let upstream: HTTPServer
  let port: Int
  let proxyAuthority: CertificateAuthority
  let seen: Seen

  final class Seen: Sendable {
    private let requests = Mutex<[HTTPRequest]>([])
    var all: [HTTPRequest] {
      requests.withLock { $0 }
    }

    /// Returns how many requests came before.
    func add(_ request: HTTPRequest) -> Int {
      requests.withLock { $0.append(request); return $0.count - 1 }
    }
  }

  init(_ handler: @escaping @Sendable (HTTPRequest, ResponseWriter, Int) -> Void) async throws {
    let authority = try CertificateAuthority(directory: directory.appending(path: "upstream"))
    proxyAuthority = try CertificateAuthority(directory: directory.appending(path: "proxy"))
    let seen = Seen()
    self.seen = seen
    upstream = try HTTPServer(tls: authority.serverContext(for: "api.test")) { handler($0, $1, seen.add($0)) }
    port = try await upstream.start()
  }

  var url: String {
    "https://api.test:\(port)"
  }

  /// A client for the real servers, as simvcr uses it.
  func upstreamClient() -> HTTPClient {
    UpstreamClient.make(
      extraCertificates: directory.appending(path: "upstream/ca.pem").path, hosts: ["api.test": "127.0.0.1"]
    )
  }

  /// A client that behaves like an app in the simulator: it uses the proxy and trusts its certificates.
  func app(proxyPort: Int) -> HTTPClient {
    var configuration = HTTPClient.Configuration(redirectConfiguration: .disallow)
    configuration.proxy = .server(host: "127.0.0.1", port: proxyPort)
    configuration.tlsConfiguration = .makeClientConfiguration()
    configuration.tlsConfiguration?.additionalTrustRoots = [.file(proxyAuthority.certificateFile.path)]
    return HTTPClient(
      eventLoopGroupProvider: .shared(MultiThreadedEventLoopGroup.singleton), configuration: configuration
    )
  }

  /// Runs `body` with an app whose traffic goes to `session`.
  @discardableResult
  func withApp<T>(_ session: any TrafficSession, _ body: (HTTPClient) async throws -> T) async throws -> T {
    let proxy = ProxyServer(authority: proxyAuthority)
    let app = try await app(proxyPort: proxy.start())
    proxy.setSession(session)
    let result: Result<T, any Error>
    do { result = try await .success(body(app)) } catch { result = .failure(error) }
    await proxy.stop()
    try await app.shutdown()
    return try result.get()
  }

  /// Records what `body` does. The upstream server is still running afterwards.
  func record(rules: Rules = Rules(), _ body: (HTTPClient) async throws -> Void) async throws -> Recording {
    let client = upstreamClient()
    let session = RecordingSession(client: client, rules: rules)
    let interactions = try await withApp(session) { app in
      try await body(app)
      return await session.finish(grace: .milliseconds(300))
    }
    try await client.shutdown()
    return Recording(test: "T/t", interactions: interactions)
  }

  func cleanUp() async {
    await upstream.stop()
    try? FileManager.default.removeItem(at: directory)
  }
}

struct Reply: Equatable {
  var status: UInt
  var body: String
  var headers: HTTPHeaders
}

extension HTTPClient {
  func send(
    _ url: String, _ method: HTTPMethod = .GET, headers: HTTPHeaders = [:], body: String? = nil
  ) async throws -> Reply {
    var request = HTTPClientRequest(url: url)
    request.method = method
    request.headers = headers
    if let body { request.body = .bytes(ByteBuffer(string: body)) }
    let response = try await execute(request, timeout: .seconds(10))
    let data = try await response.body.collect(upTo: 1 << 24)
    return Reply(status: response.status.code, body: String(buffer: data), headers: response.headers)
  }
}
