import AsyncHTTPClient
import Foundation
import SimVCRCore
@testable import SimVCRProxy
import Testing

/// `includeHosts` and `placeholderImages` in simvcr.json.
struct HostRuleTests {
  @Test func `hosts that are not included work while recording, are counted and are blocked in replay`()
    async throws
  {
    let fixture = try await Fixture { _, response, _ in response.send(status: 200) }
    let rules = Rules(includeHosts: ["other.test"])
    let client = fixture.upstreamClient()
    let recorder = RecordingSession(client: client, rules: rules)
    let interactions = try await fixture.withApp(recorder) { app in
      let status = try await app.send(fixture.url).status
      #expect(status == 200)
      return await recorder.finish(grace: .milliseconds(300))
    }
    try await client.shutdown()
    #expect(interactions.isEmpty)
    #expect(recorder.excluded.all == ["api.test": 1])

    let player = ReplaySession(recording: Recording(test: "T/t", interactions: []), rules: rules)
    try await fixture.withApp(player) { app in
      await #expect(throws: (any Error).self) { try await app.send(fixture.url) }
    }
    #expect(player.player.unmatched.isEmpty)
    #expect(player.excluded.all["api.test", default: 0] >= 1)
    #expect(fixture.seen.all.count == 1)
    await fixture.cleanUp()
  }

  @Test func `images of placeholder hosts are saved without content and replayed as the placeholder`() async throws {
    let jpeg = Data(repeating: 0xFF, count: 50000)
    let fixture = try await Fixture { request, response, _ in
      if request.url.hasSuffix(".jpg") {
        response.send(status: 200, headers: [Header("Content-Type", "image/jpeg"), Header("ETag", "1")], body: jpeg)
      } else {
        response.send(status: 200, headers: [Header("Content-Type", "application/json")], body: Data("{}".utf8))
      }
    }
    var recorded: Reply?
    let recording = try await fixture.record(rules: Rules(placeholderImages: ["api.test"])) { app in
      recorded = try await app.send(fixture.url + "/a.jpg")
      _ = try await app.send(fixture.url + "/data")
    }
    // While recording, the app gets the real image.
    #expect(recorded?.body == String(decoding: jpeg, as: UTF8.self))
    guard case let .response(image) = recording.interactions.first?.outcome,
          case let .response(data) = recording.interactions.last?.outcome
    else {
      Issue.record("No recording")
      return
    }
    #expect(image.body.isEmpty)
    #expect(image.placeholder == true)
    #expect(data.body == Data("{}".utf8))
    #expect(data.placeholder == nil)
    await fixture.upstream.stop()

    let session = ReplaySession(recording: recording, rules: Rules())
    try await fixture.withApp(session) { app in
      let reply = try await app.send(fixture.url + "/a.jpg")
      #expect(reply.status == 200)
      #expect(reply.headers["Content-Type"] == ["image/png"])
      #expect(reply.headers["ETag"].isEmpty)
      #expect(reply.body == String(decoding: PlaceholderImage.png, as: UTF8.self))
    }
    await fixture.cleanUp()
  }
}
