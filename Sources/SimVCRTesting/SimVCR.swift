import Foundation
import XCTest

/// Tells simvcr, running on the Mac, when a UI test starts and ends.
public enum SimVCR {
  public struct Failure: Error, LocalizedError, CustomStringConvertible {
    public let description: String
    public var errorDescription: String? {
      description
    }
  }

  private struct Session: Decodable {
    var id: String
  }

  private struct FinishResult: Decodable {
    var unmatched: [Unmatched]
  }

  private struct Unmatched: Decodable {
    var method: String
    var url: String
    var reason: String
  }

  /// Call this in `setUpWithError`, before the app is launched. When it returns, the simulator's traffic is being
  /// recorded or replayed for this test. The end of the test is reported automatically. The test fails if the app
  /// made a request that was not recorded.
  ///
  /// - Parameter app: Terminated before the test ends, so that its late requests cannot reach the next test.
  ///   Leave it out for the target app of the UI test bundle.
  public static func start(for testCase: XCTestCase, app: XCUIApplication? = nil) throws {
    guard let udid = ProcessInfo.processInfo.environment["SIMULATOR_UDID"] else {
      throw Failure(description: "simvcr only works in the iOS Simulator")
    }
    let body = try JSONEncoder().encode(["udid": udid, "test": name(of: testCase)])
    let session: Session = try post("", body)

    // XCTest calls the block on the thread that runs the test.
    nonisolated(unsafe) let run = testCase
    testCase.addTeardownBlock {
      MainActor.assumeIsolated {
        let app = app ?? XCUIApplication()
        if app.state != .notRunning { app.terminate() }
      }
      let passed = run.testRun?.totalFailureCount == 0 && run.testRun?.hasBeenSkipped == false
      let result: FinishResult = try post("/\(session.id)/finish", JSONEncoder().encode(["passed": passed]))
      // One failure for all: with `continueAfterFailure` off, only the first would be reported.
      if !result.unmatched.isEmpty {
        let requests = result.unmatched.map { "\($0.method) \($0.url): \($0.reason)" }
        XCTFail("simvcr has no response for " + requests.joined(separator: "\n"))
      }
    }
  }

  /// `-[LoginTests testLogin]` becomes `LoginTests/testLogin`.
  static func name(of testCase: XCTestCase) -> String {
    var name = testCase.name.trimmingCharacters(in: CharacterSet(charactersIn: "-[]"))
    // Objective-C selectors of throwing and async tests.
    for suffix in ["AndReturnError:", "WithCompletionHandler:"] where name.hasSuffix(suffix) {
      name.removeLast(suffix.count)
    }
    return name.replacingOccurrences(of: " ", with: "/")
  }

  private static func post<Response: Decodable>(_ path: String, _ body: Data) throws -> Response {
    let port = ProcessInfo.processInfo.environment["SIMVCR_PORT"].flatMap(Int.init) ?? 8973
    guard let url = URL(string: "http://127.0.0.1:\(port)/v1/sessions\(path)") else {
      throw Failure(description: "Invalid simvcr port \(port)")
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
      throw Failure(description: "Cannot reach simvcr on port \(port) (\(reason)). Is simvcr record or replay running?")
    }
    guard (200 ..< 300).contains(response.statusCode) else {
      let message = try? JSONDecoder().decode([String: String].self, from: data)["error"]
      throw Failure(description: "simvcr: \(message ?? "status \(response.statusCode)")")
    }
    return try JSONDecoder().decode(Response.self, from: data)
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
}
