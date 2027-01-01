import Foundation

/// The simvcr that serves this test run, or the launcher.
struct Connection {
  private struct ServerRequest: Encodable {
    var `protocol` = HelperProtocol.version
    var source: String
    var pid = getpid()
  }

  private struct Server: Decodable {
    var port: Int
  }

  private static let lock = NSLock()
  private nonisolated(unsafe) static var found: Connection?

  let port: Int
  /// What to do if nothing answers.
  let advice: String

  /// The simvcr that runs these tests, or the one that the launcher names. Asks the launcher only once, so that a
  /// test run does not change between recording and replay. `source` is the folder of the test's source file.
  static func find(source: String) throws -> Connection {
    let environment = ProcessInfo.processInfo.environment
    if let port = environment["SIMVCR_PORT"].flatMap(Int.init) {
      return Connection(port: port, advice: "Is simvcr record or replay running?")
    }
    return try lock.withLock {
      if let found { return found }
      let launcher = Connection(
        port: environment["SIMVCR_LAUNCHER_PORT"].flatMap(Int.init) ?? 8973,
        advice: "To run tests from Xcode, simvcr must be installed once. Run: simvcr install"
      )
      let request = try JSONEncoder().encode(ServerRequest(source: source))
      let server: Server = try launcher.post("servers", request)
      let connection = Connection(
        port: server.port,
        advice: "It ended during this test run. Run the tests again. Log: ~/Library/Logs/simvcr.log"
      )
      found = connection
      return connection
    }
  }

  func post<Response: Decodable>(_ path: String, _ body: Data) throws -> Response {
    guard let url = URL(string: "http://127.0.0.1:\(port)/v1/\(path)") else {
      throw SimVCR.Failure(description: "Invalid simvcr port \(port)")
    }
    var request = URLRequest(url: url, timeoutInterval: 120)
    request.httpMethod = "POST"
    request.httpBody = body
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")

    let configuration = URLSessionConfiguration.ephemeral
    // Not through the proxy that simvcr sets.
    configuration.connectionProxyDictionary = [:]
    let session = URLSession(configuration: configuration)
    defer { session.finishTasksAndInvalidate() }

    let reply = Reply()
    session.dataTask(with: request) { data, response, error in
      reply.finish(data, response as? HTTPURLResponse, error)
    }.resume()
    reply.wait()
    guard let data = reply.data, let response = reply.response else {
      let reason = reply.error?.localizedDescription ?? "no response"
      throw SimVCR.Failure(description: "Cannot reach simvcr on port \(port) (\(reason)). \(advice)")
    }
    guard (200 ..< 300).contains(response.statusCode) else {
      let message = try? JSONDecoder().decode([String: String].self, from: data)["error"]
      throw SimVCR.Failure(description: "simvcr: \(message ?? "status \(response.statusCode)")")
    }
    return try JSONDecoder().decode(Response.self, from: data)
  }
}

/// Carries the result to the waiting thread. The semaphore orders the accesses.
private final class Reply: @unchecked Sendable {
  private let semaphore = DispatchSemaphore(value: 0)
  private(set) var data: Data?
  private(set) var response: HTTPURLResponse?
  private(set) var error: (any Error)?

  func finish(_ data: Data?, _ response: HTTPURLResponse?, _ error: (any Error)?) {
    self.data = data
    self.response = response
    self.error = error
    semaphore.signal()
  }

  func wait() {
    semaphore.wait()
  }
}
