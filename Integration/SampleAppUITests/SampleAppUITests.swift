import SimVCRTesting
import XCTest

@MainActor
class SampleTestCase: XCTestCase {
  let app = XCUIApplication()

  override func setUp() async throws {
    continueAfterFailure = false
    try await meetOtherSimulator()
    let environment = ProcessInfo.processInfo.environment
    try SimVCR.start(
      for: self, separateBy: environment["SEPARATE"] == nil ? [] : .device,
      recordings: environment["RECORDINGS_FOLDER"]
    )
    app.launch()
  }

  /// Waits until tests run on two simulators, when the integration script asks for it. Otherwise a fast simulator
  /// could run all tests before a slow one has started.
  private func meetOtherSimulator() async throws {
    let environment = ProcessInfo.processInfo.environment
    guard let folder = environment["MEETING_POINT"], let udid = environment["SIMULATOR_UDID"] else { return }
    try Data().write(to: URL(filePath: folder).appending(path: udid))
    let deadline = Date(timeIntervalSinceNow: 420)
    while try FileManager.default.contentsOfDirectory(atPath: folder).count < 2 {
      try XCTSkipIf(Date() > deadline, "No other simulator came")
      try await Task.sleep(for: .milliseconds(200))
    }
  }

  /// `comparison` is `==`, or `MATCHES` for a regular expression.
  func expectResults(
    _ expected: String, comparison: String = "==", timeout: TimeInterval = 30, file: StaticString = #filePath,
    line: UInt = #line
  ) {
    let results = app.staticTexts["results"]
    let matches = NSPredicate(format: "label \(comparison) %@", expected)
    let expectation = XCTNSPredicateExpectation(predicate: matches, object: results)
    let outcome = XCTWaiter.wait(for: [expectation], timeout: timeout)
    XCTAssertEqual(outcome, .completed, "Got \"\(results.label)\"", file: file, line: line)
  }
}

final class RequestTests: SampleTestCase {
  /// The server counts requests, so a wrong order or a cached response shows.
  func testRepeatedRequests() {
    for count in 1 ... 3 {
      app.buttons["Count"].tap()
      expectResults((1 ... count).map { "/count \($0)" }.joined(separator: ", "))
    }
  }

  func testConcurrentPosts() {
    app.buttons["Post"].tap()
    expectResults("10 correct")
  }
}

final class SystemProcessTests: SampleTestCase {
  func testWebView() {
    app.buttons["Web"].tap()
    XCTAssertTrue(app.webViews.staticTexts["page got /page-data 1"].waitForExistence(timeout: 30))
  }

  func testBackgroundDownload() {
    app.buttons["Background"].tap()
    // iOS decides when it starts.
    expectResults("/background 1", timeout: 120)
  }
}

/// The integration script checks which of these get a recording.
final class ResultTests: SampleTestCase {
  func testSkipped() throws {
    throw XCTSkip("Skipped after simvcr has started")
  }

  func testFailingTearDown() {}

  /// Not async: XCTest hangs when an async tearDown fails and `continueAfterFailure` is off.
  override nonisolated func tearDownWithError() throws {
    if name.contains("testFailingTearDown"), ProcessInfo.processInfo.environment["MISBEHAVE"] == "1" {
      XCTFail("Failed in tearDown")
    }
  }
}

/// Makes a used-up and an unknown request when it is told to misbehave. The integration script expects it to fail
/// with `MISBEHAVE=1` and `simvcr replay --strict`, and to pass otherwise.
final class MisbehavingTests: SampleTestCase {
  func testMisbehaving() {
    app.buttons["Single"].tap()
    expectResults("/single 1")
    switch ProcessInfo.processInfo.environment["MISBEHAVE"] {
    case "1":
      app.buttons["Single"].tap()
      expectResults("/single 1, status 599")
      app.buttons["Unknown"].tap()
      expectResults("/single 1, status 599, status 599")
    case "offline":
      app.buttons["Single"].tap()
      expectResults("/single 1, error -?[0-9]+", comparison: "MATCHES")
      app.buttons["Unknown"].tap()
      expectResults("/single 1, error -?[0-9]+, error -?[0-9]+", comparison: "MATCHES")
    case "recorded":
      // The server was started again for --record-missing, so it counts from 1 again.
      app.buttons["Single"].tap()
      expectResults("/single 1, /single 1")
      app.buttons["Unknown"].tap()
      expectResults("/single 1, /single 1, /unknown 1")
    default:
      break
    }
  }
}
