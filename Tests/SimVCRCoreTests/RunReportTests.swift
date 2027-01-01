@testable import SimVCRCore
import Testing

struct RunReportTests {
  private func miss(_ url: String, _ method: String = "GET") -> Unmatched {
    Unmatched(method: method, url: url, reason: "never recorded")
  }

  @Test func `groups requests by host, most requests first`() {
    var report = RunReport(mode: "replay")
    let one = [miss("https://sdk.example/e?id=1"), miss("https://sdk.example/e?id=2")]
    let two = [miss("https://sdk.example/e"), miss("https://api.example/x", "POST")]
    report.finished("A/testOne", misses: one, action: .blocked)
    report.finished("A/testTwo", misses: two, action: .blocked)
    report.finished("A/testThree", action: .blocked)

    #expect(report.hosts == [
      RunReport.Host(
        name: "sdk.example", action: .blocked, requests: 3, tests: ["A/testOne", "A/testTwo"],
        endpoints: [RunReport.Endpoint(name: "GET https://sdk.example/e", requests: 3)]
      ),
      RunReport.Host(
        name: "api.example", action: .blocked, requests: 1, tests: ["A/testTwo"],
        endpoints: [RunReport.Endpoint(name: "POST https://api.example/x", requests: 1)]
      ),
    ])
    #expect(report.lines == [
      "4 requests in 2 of 3 tests had no recording:",
      "  sdk.example: 3 requests blocked in 2 tests",
      "  api.example: 1 request blocked in 1 test",
    ])
  }

  @Test func `says nothing when every request had a recording`() {
    var report = RunReport(mode: "replay")
    report.finished("A/testOne", action: .blocked)
    #expect(report.lines.isEmpty)
    #expect(report.markdown() == "### simvcr replay\n\nEvery request of 1 test had a recording.\n")
  }

  @Test func `markdown has a table and the endpoints of each host`() {
    var report = RunReport(mode: "replay")
    let misses = [miss("https://a.example/one"), miss("https://a.example/two`")]
    report.finished("A/testOne", misses: misses, action: .failed)
    report.finished("A/testOne", misses: [miss("https://a.example/one")], action: .failed)
    let markdown = report.markdown(maxEndpoints: 1)
    #expect(markdown.contains("| `a.example` | 3 | 1 | failed the test |"))
    #expect(markdown.contains("- `GET https://a.example/one` ×2"))
    #expect(markdown.contains("- and 1 other endpoint"))
    #expect(markdown.contains("<summary><code>a.example</code> (failed the test)</summary>"))
    #expect(!markdown.contains("two`"))
  }

  @Test func `hosts that are not included are listed in one line`() {
    var report = RunReport(mode: "replay")
    report.finished("A/testOne", action: .blocked, excluded: ["sdk.example": 2, "ads.example": 5])
    report.finished("A/testTwo", action: .blocked, excluded: ["sdk.example": 4])
    #expect(report.lines == ["Not in includeHosts, so not recorded: sdk.example (6), ads.example (5)"])
    #expect(report.markdown().hasSuffix("\nNot in `includeHosts`, so not recorded: sdk.example (6), ads.example (5)\n"))
  }

  @Test func `a recording run lists what it saved`() {
    var report = RunReport(mode: "record")
    report.finished("A/testOne", action: .recorded)
    report.finished("A/testTwo", action: .recorded)
    report.saved("A/testOne")
    #expect(report.markdown() == "### simvcr record\n\nSaved 1 recording of 2 tests.\n")
  }
}
