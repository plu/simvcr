import Foundation
import SimVCRCore
import Synchronization

/// Handles the requests of one test.
public protocol TrafficSession: Sendable {
  /// Called in arrival order, from the connection's event loop. Must not block.
  func handle(_ request: RecordedRequest, host: String, response: ResponseWriter)
}

/// The proxy of one simulator. Between tests it has no session and refuses everything.
public final class ProxyServer: Sendable {
  private let session = Mutex<(any TrafficSession)?>(nil)
  private let server = Mutex<HTTPServer?>(nil)
  private let authority: CertificateAuthority
  /// Those of the latest test. They still count between tests.
  private let rules: Mutex<Rules>
  private let log: Log
  private let rejected = Mutex<Set<String>>([])

  public init(authority: CertificateAuthority, rules: Rules = Rules(), log: @escaping Log = { _ in }) {
    self.authority = authority
    self.rules = Mutex(rules)
    self.log = log
  }

  public func start(port: Int = 0) async throws -> Int {
    let server = HTTPServer(
      interceptTLS: { [authority] in try authority.serverContext(for: $0) },
      log: log,
      onRejected: { [weak self] in self?.reportRejection(of: $0) },
      onRequest: { [weak self] in self?.handle($0, $1) }
    )
    self.server.withLock { $0 = server }
    return try await server.start(port: port)
  }

  /// Switches to another test. Connections of the previous one are closed.
  public func setSession(_ new: (any TrafficSession)?, rules newRules: Rules? = nil) {
    if let newRules { rules.withLock { $0 = newRules } }
    session.withLock { $0 = new }
    server.withLock { $0 }?.closeConnections()
  }

  public func stop() async {
    await server.withLock { $0 }?.stop()
  }

  /// Once per origin, as apps tend to try again.
  private func reportRejection(of origin: String) {
    guard let host = URLComponents(string: origin)?.host, !rules.withLock({ $0.ignores(host: host) }),
          rejected.withLock({ $0.insert(origin).inserted }) else { return }
    log("The TLS connection to \(origin) was refused by the app. It may pin certificates.")
  }

  private func handle(_ request: HTTPRequest, _ response: ResponseWriter) {
    guard let host = URLComponents(string: request.url)?.host else {
      return response.send(status: 400, json: ["error": "simvcr: this is a proxy, not a web server"])
    }
    guard let session = session.withLock({ $0 }) else {
      return response.send(status: 503, json: ["error": "simvcr: no test is running"])
    }
    let recorded = RecordedRequest(
      method: request.method, url: request.url, headers: Headers.endToEnd(request.headers), body: request.body
    )
    session.handle(recorded, host: host, response: response)
  }
}

enum Headers {
  /// These describe a single connection and are not passed on.
  private static let hopByHop: Set = [
    "connection", "proxy-connection", "proxy-authenticate", "proxy-authorization", "keep-alive", "te", "trailer",
    "transfer-encoding", "upgrade",
  ]
  /// These would make later requests differ: by skipping them, or by moving them to HTTP/3 or HTTPS.
  private static let sticky: Set = [
    "cache-control", "pragma", "expires", "age", "alt-svc", "strict-transport-security",
  ]

  static func endToEnd(_ headers: [Header]) -> [Header] {
    headers.filter { !hopByHop.contains($0.name.lowercased()) }
  }

  static func forServer(_ headers: [Header]) -> [Header] {
    let replaced: Set = ["host", "content-length", "if-none-match", "if-modified-since"]
    return headers.filter { !replaced.contains($0.name.lowercased()) }
  }

  static func forApp(_ headers: [Header]) -> [Header] {
    endToEnd(headers).filter { !sticky.contains($0.name.lowercased()) } + [Header("Cache-Control", "no-store")]
  }
}
