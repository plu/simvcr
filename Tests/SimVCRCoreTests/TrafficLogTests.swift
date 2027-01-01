import Foundation
@testable import SimVCRCore
import Testing

struct TrafficLogTests {
  private func request(_ url: String, _ method: String = "GET", body: String = "") -> RecordedRequest {
    let headers = [Header("Content-Type", "application/json"), Header("Authorization", "secret")]
    return RecordedRequest(method: method, url: url, headers: headers, body: Data(body.utf8))
  }

  private func interaction(_ request: RecordedRequest, status: Int = 200) -> Interaction {
    Interaction(request: request, outcome: .response(RecordedResponse(status: status)))
  }

  @Test func `replay shows a miss next to what was recorded instead`() {
    let recording = Recording(test: "A/testOne", interactions: [
      interaction(request("https://a.example/users")),
      interaction(request("https://a.example/login", "POST", body: #"{"device":"X2"}"#)),
    ])
    let player = Player(recording: recording, rules: Rules())
    _ = player.next(for: request("https://a.example/users"))
    _ = player.next(for: request("https://a.example/login", "POST", body: #"{"device":"X1"}"#))
    let log = TrafficLog(replaying: "A/testOne", player: player, action: .blocked, excluded: ["ads.example": 2])
    #expect(log.text == """
    A/testOne, replayed by simvcr

    Requests without a recording, marked with "!": 1. They were blocked, as if the app were offline.

    Requests:
       1 GET https://a.example/users → 200
    !  2 POST https://a.example/login → never recorded
           sent: {"device":"X1"}

    Recorded, but not requested:
         POST https://a.example/login
           sent: {"device":"X2"}

    Not in includeHosts:
         ads.example (2)

    """)
  }

  @Test func `a recording lists how each request ended, without bodies`() {
    let secret = request("https://a.example/x", "POST", body: "secret")
    let broken = RecordedResponse(status: 200, ending: .broken)
    let open = RecordedResponse(status: 200, ending: .open)
    let outcomes: [Interaction.Outcome] = [
      .response(RecordedResponse(status: 500)), .response(broken), .response(open), .failure("refused"), .pending,
    ]
    let recording = Recording(test: "A/testOne", interactions: outcomes.map {
      Interaction(request: secret, outcome: $0)
    })
    #expect(TrafficLog(recording: recording).text == """
    A/testOne, recorded by simvcr

    Requests:
       1 POST https://a.example/x → 500
       2 POST https://a.example/x → 200, then the connection broke
       3 POST https://a.example/x → 200, still open when the test ended
       4 POST https://a.example/x → failed: refused
       5 POST https://a.example/x → no answer before the test ended

    """)
  }

  @Test func `a test without requests says so`() {
    let log = TrafficLog(recording: Recording(test: "A/testOne", interactions: []))
    #expect(log.text == "A/testOne, recorded by simvcr\n\nThe app made no requests.\n")
  }

  @Test func `bodies are shortened, and binary ones are not shown`() {
    #expect(TrafficLog.describe(Data()) == nil)
    #expect(TrafficLog.describe(Data([0xFF, 0xFE])) == "2 bytes that are not text")
    let limit = TrafficLog.bodyLimit
    let exact = String(repeating: "a", count: limit)
    #expect(TrafficLog.describe(Data(exact.utf8)) == exact)
    #expect(TrafficLog.describe(Data((exact + "b").utf8)) == "\(exact)… (\(limit + 1) bytes in total)")
  }
}
