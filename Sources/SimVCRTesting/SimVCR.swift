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
    var mode: String
  }

  private struct FinishResult: Decodable {
    var unmatched: [Unmatched]
    /// Nil from a simvcr that is older than this helper.
    var traffic: String?
  }

  private struct Unmatched: Decodable {
    var method: String
    var url: String
    var reason: String
  }

  /// Call this in `setUp`, before the app is launched. When it returns, the simulator's traffic is being recorded or
  /// replayed for this test. The end of the test is reported automatically. With `simvcr replay --strict`, the test
  /// fails if the app made a request that was not recorded.
  ///
  /// A failed test gets an attachment, `simvcr-traffic.txt`, that lists the requests of the app and marks those
  /// without a recording. By default they are blocked, which the failure itself does not mention.
  ///
  /// - Parameter app: Terminated now and right after the test method, so that its requests cannot reach another test.
  ///   Leave it out for the target app of the UI test bundle.
  public static func start(for testCase: XCTestCase, app: XCUIApplication? = nil) throws {
    guard let udid = ProcessInfo.processInfo.environment["SIMULATOR_UDID"] else {
      throw Failure(description: "simvcr only works in the iOS Simulator")
    }
    // It is still running if the previous test crashed.
    onMainThread { terminate(app) }
    let body = try JSONEncoder().encode(["udid": udid, "test": name(of: testCase)])
    let session: Session = try post("", body)
    nonisolated(unsafe) let testCase = testCase
    if session.mode == "record" {
      onMainThread { ResultReporter.shared.add(session.id, for: testCase) }
    }

    testCase.addTeardownBlock {
      onMainThread { terminate(app) }
      let result: FinishResult = try post("/\(session.id)/finish", Data("{}".utf8))
      if let traffic = result.traffic { attach(traffic, to: testCase) }
      // One failure for all: with `continueAfterFailure` off, only the first would be reported.
      if !result.unmatched.isEmpty {
        let requests = result.unmatched.map { "\($0.method) \($0.url): \($0.reason)" }
        XCTFail("simvcr has no response for " + requests.joined(separator: "\n"))
      }
    }
  }

  private static func attach(_ traffic: String, to testCase: XCTestCase) {
    let attachment = XCTAttachment(data: Data(traffic.utf8), uniformTypeIdentifier: "public.plain-text")
    attachment.name = "simvcr-traffic.txt"
    // `tearDown` can still fail the test, so Xcode has to decide whether to keep it.
    attachment.lifetime = .deleteOnSuccess
    testCase.add(attachment)
  }

  @MainActor
  private static func terminate(_ app: XCUIApplication?) {
    let app = app ?? XCUIApplication()
    if app.state != .notRunning { app.terminate() }
  }

  /// `setUp` can run on any thread when it is async.
  private static func onMainThread(_ body: @MainActor () -> Void) {
    if Thread.isMainThread {
      MainActor.assumeIsolated(body)
    } else {
      DispatchQueue.main.sync { MainActor.assumeIsolated(body) }
    }
  }

  /// Tells simvcr whether a recorded test passed. `tearDown` can still fail a test, and only an observer runs later.
  @MainActor
  private final class ResultReporter: NSObject, @preconcurrency XCTestObservation {
    static let shared = ResultReporter()
    private var sessions: [ObjectIdentifier: String] = [:]

    override private init() {
      super.init()
      XCTestObservationCenter.shared.addTestObserver(self)
    }

    func add(_ session: String, for testCase: XCTestCase) {
      sessions[ObjectIdentifier(testCase)] = session
    }

    func testCaseDidFinish(_ testCase: XCTestCase) {
      guard let session = sessions.removeValue(forKey: ObjectIdentifier(testCase)), let run = testCase.testRun else {
        return
      }
      let result = run.totalFailureCount > 0 ? "failed" : run.hasBeenSkipped ? "skipped" : "passed"
      do {
        let _: [String: String] = try post("/\(session)/result", JSONEncoder().encode(["result": result]))
      } catch {
        // Too late to fail the test. simvcr itself reports recordings that it could not save.
        print("simvcr: the result of \(name(of: testCase)) was not accepted: \(error)")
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
