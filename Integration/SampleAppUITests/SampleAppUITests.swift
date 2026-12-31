import SimVCRTesting
import XCTest

@MainActor
class SampleTestCase: XCTestCase {
  let app = XCUIApplication()

  override func setUp() async throws {
    continueAfterFailure = false
    try SimVCR.start(for: self)
    app.launch()
  }

  func expectResults(
    _ expected: String, timeout: TimeInterval = 30, file: StaticString = #filePath, line: UInt = #line
  ) {
    let results = app.staticTexts["results"]
    let matches = NSPredicate(format: "label == %@", expected)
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

/// The integration script expects these to fail when they are told to misbehave.
final class MisbehavingTests: SampleTestCase {
  func testMisbehaving() {
    let misbehaves = ProcessInfo.processInfo.environment["MISBEHAVE"] == "1"
    app.buttons["Single"].tap()
    expectResults("/single 1")
    if misbehaves {
      app.buttons["Single"].tap()
      expectResults("/single 1, status 599")
      app.buttons["Unknown"].tap()
      expectResults("/single 1, status 599, status 599")
    }
  }
}
