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
    var `protocol`: Int?
    var id: String
    var mode: String
  }

  private struct StartRequest: Encodable {
    var `protocol` = HelperProtocol.version
    var pid = getpid()
    var udid: String
    var test: String
    var directory: String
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
  /// - Parameters:
  ///   - app: Terminated now and right after the test method, so that its requests cannot reach another test. Leave
  ///     it out for the target app of the UI test bundle.
  ///   - separateBy: What gets recordings of its own. By default, all simulators share them.
  ///   - recordings: The folder with the recordings, absolute or relative to the file that calls this. The default is
  ///     `Recordings` next to that file. Pass it if the tests are built in one place and run in another.
  ///   - filePath: The file that calls this. A wrapper in a shared package should pass on that of its own caller.
  public static func start(
    for testCase: XCTestCase, app: XCUIApplication? = nil, separateBy: RecordingSeparation = [],
    recordings: String? = nil, filePath: StaticString = #filePath
  ) throws {
    let environment = ProcessInfo.processInfo.environment
    guard let udid = environment["SIMULATOR_UDID"] else {
      throw Failure(description: "simvcr only works in the iOS Simulator")
    }
    // It is still running if the previous test crashed.
    onMainThread { terminate(app) }
    let folder = separateBy.folder(environment: environment).map { $0 + "/" } ?? ""
    let source = URL(fileURLWithPath: "\(filePath)").deletingLastPathComponent()
    let directory = URL(fileURLWithPath: recordings ?? "Recordings", relativeTo: source).standardizedFileURL.path
    let connection = try Connection.find(source: source.path)
    let request = StartRequest(udid: udid, test: folder + name(of: testCase), directory: directory)
    let body = try JSONEncoder().encode(request)
    let session: Session = try connection.post("sessions", body)
    guard session.protocol == HelperProtocol.version else {
      throw Failure(description: "This simvcr is too old for the UI test helper. Update simvcr.")
    }
    nonisolated(unsafe) let testCase = testCase
    if session.mode == "record" {
      onMainThread { ResultReporter.shared.add(session.id, connection, for: testCase) }
    }

    testCase.addTeardownBlock {
      onMainThread { terminate(app) }
      let result: FinishResult = try connection.post("sessions/\(session.id)/finish", Data("{}".utf8))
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
    private var sessions: [ObjectIdentifier: (id: String, connection: Connection)] = [:]

    override private init() {
      super.init()
      XCTestObservationCenter.shared.addTestObserver(self)
    }

    func add(_ session: String, _ connection: Connection, for testCase: XCTestCase) {
      sessions[ObjectIdentifier(testCase)] = (session, connection)
    }

    func testCaseDidFinish(_ testCase: XCTestCase) {
      guard let session = sessions.removeValue(forKey: ObjectIdentifier(testCase)), let run = testCase.testRun else {
        return
      }
      let result = run.totalFailureCount > 0 ? "failed" : run.hasBeenSkipped ? "skipped" : "passed"
      do {
        let body = try JSONEncoder().encode(["result": result])
        let _: [String: String] = try session.connection.post("sessions/\(session.id)/result", body)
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
}
