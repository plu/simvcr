import AsyncHTTPClient
import Foundation
import NIOHTTP1
import NIOPosix
import SimVCRCore
@testable import SimVCRProxy
import Synchronization
import Testing

private final class FakeSimulators: SimulatorControlling {
  let ports = Mutex<[String: Int]>([:])
  let isLost = Mutex(false)

  func trust(certificate _: URL, udid _: String) {}

  func setProxy(port: Int, udid: String) {
    ports.withLock { $0[udid] = port }
  }

  func proxyWasLost(udid _: String) -> Bool {
    isLost.withLock { $0 }
  }

  func clearProxy(udid: String) {
    ports.withLock { $0[udid] = nil }
  }
}

/// Talks to the control server over HTTP, like the UI test helper.
private struct Setup {
  let fixture: Fixture
  let simulators = FakeSimulators()
  let manager: SessionManager
  let server: ControlServer
  let http = HTTPClient(eventLoopGroupProvider: .shared(MultiThreadedEventLoopGroup.singleton))
  let base: String
  let udid = UUID().uuidString

  init(_ mode: Mode, _ fixture: Fixture, policy: ReplayPolicy = .strict) async throws {
    self.fixture = fixture
    manager = try SessionManager(
      mode: mode, policy: policy, store: RecordingStore(directory: fixture.directory),
      authority: fixture.proxyAuthority, client: fixture.upstreamClient(), control: simulators
    )
    server = ControlServer(manager: manager)
    base = try await "http://127.0.0.1:\(server.start(port: 0))/v1/sessions"
  }

  func post(_ path: String, _ body: String, type: String = "application/json") async throws -> Reply {
    try await http.send(base + path, .POST, headers: ["Content-Type": type], body: body)
  }

  func start(_ test: String = "LoginTests/testLogin", udid: String? = nil) async throws -> String {
    try await startSession(test, udid: udid).id
  }

  func startSession(_ test: String, udid: String? = nil) async throws -> (id: String, mode: String) {
    let reply = try await post("", #"{"udid": "\#(udid ?? self.udid)", "test": "\#(test)"}"#)
    let json = try JSONSerialization.jsonObject(with: Data(reply.body.utf8)) as? [String: String]
    #expect(reply.status == 201, "\(reply.body)")
    return try (#require(json?["id"]), #require(json?["mode"]))
  }

  func end(_ id: String) async throws -> FinishResult {
    try await JSONDecoder().decode(FinishResult.self, from: Data(post("/\(id)/finish", "{}").body.utf8))
  }

  func finish(_ id: String, _ result: String = "passed") async throws {
    #expect(try await end(id).unmatched.isEmpty)
    #expect(try await post("/\(id)/result", #"{"result": "\#(result)"}"#).status == 200)
  }

  func request(_ url: String, udid: String? = nil) async throws -> Reply {
    let ports = simulators.ports.withLock { $0 }
    let port = try #require(ports[udid ?? self.udid])
    let app = fixture.app(proxyPort: port)
    let reply: Result<Reply, any Error>
    do { reply = try await .success(app.send(url)) } catch { reply = .failure(error) }
    try await app.shutdown()
    return try reply.get()
  }

  func stop() async throws {
    await manager.shutdown()
    await server.stop()
    try await http.shutdown()
    let remaining = simulators.ports.withLock { $0 }
    #expect(remaining.isEmpty)
  }
}

struct ControlTests {
  private func fixture() async throws -> Fixture {
    try await Fixture { _, response, index in response.send(status: 200, body: Data("\(index)".utf8)) }
  }

  @Test func `each test is recorded and replayed separately`() async throws {
    let fixture = try await fixture()
    let recorder = try await Setup(.record, fixture)
    for test in ["A/testOne", "A/testTwo"] {
      let id = try await recorder.start(test)
      _ = try await recorder.request(fixture.url)
      try await recorder.finish(id)
    }
    try await recorder.stop()
    await fixture.upstream.stop()

    let player = try await Setup(.replay, fixture)
    let id = try await player.start("A/testTwo")
    #expect(try await player.request(fixture.url).body == "1")
    #expect(try await player.request(fixture.url).status == 599)
    let result = try await player.end(id)
    #expect(result.unmatched.map(\.reason) == ["the only recording is already used"])
    #expect(result.traffic.contains("!  2 GET \(fixture.url)/ → the only recording is already used"))
    #expect(try await player.request(fixture.url).status == 503)
    try await player.stop()
    await fixture.cleanUp()
  }

  @Test func `lenient replay blocks a request without a recording and does not fail the test`() async throws {
    let fixture = try await fixture()
    let recorder = try await Setup(.record, fixture)
    let id = try await recorder.start("A/testOne")
    _ = try await recorder.request(fixture.url)
    try await recorder.finish(id)
    try await recorder.stop()
    await fixture.upstream.stop()

    let player = try await Setup(.replay, fixture, policy: .lenient)
    let session = try await player.startSession("A/testOne")
    #expect(session.mode == "replay")
    #expect(try await player.request(fixture.url).body == "0")
    await #expect(throws: (any Error).self) { try await player.request(fixture.url + "/new?token=1") }
    let result = try await player.end(session.id)
    #expect(result.unmatched.isEmpty)
    #expect(result.traffic.contains("GET \(fixture.url)/new?token=1 → never recorded"))
    let report = await player.manager.runReport
    #expect(report.misses.map(\.action) == [.blocked])
    #expect(report.hosts.map(\.name) == ["api.test"])
    #expect(report.hosts.first?.endpoints.map(\.name) == ["GET \(fixture.url)/new"])
    try await player.stop()
    await fixture.cleanUp()
  }

  @Test func `record-missing adds new requests to the recording of a passed test`() async throws {
    let fixture = try await fixture()
    let store = RecordingStore(directory: fixture.directory)
    let recorder = try await Setup(.record, fixture)
    for test in ["A/testOne", "A/testTwo"] {
      let id = try await recorder.start(test)
      _ = try await recorder.request(fixture.url)
      try await recorder.finish(id)
    }
    try await recorder.stop()
    let untouched = try #require(try store.load("A/testTwo"))

    let player = try await Setup(.replay, fixture, policy: .recordMissing)
    let one = try await player.startSession("A/testOne")
    #expect(one.mode == "record")
    #expect(try await player.request(fixture.url).body == "0")
    #expect(try await player.request(fixture.url).body == "2")
    #expect(try await player.request(fixture.url + "/new").body == "3")
    let result = try await player.end(one.id)
    #expect(result.traffic.contains("Answered by the real server:\n     GET \(fixture.url)/ → 200\n"))
    #expect(try await player.post("/\(one.id)/result", #"{"result": "passed"}"#).status == 200)
    let two = try await player.start("A/testTwo")
    #expect(try await player.request(fixture.url).body == "1")
    try await player.finish(two)
    #expect(await player.manager.runReport.saved == ["A/testOne"])
    try await player.stop()

    let urls = try store.load("A/testOne")?.interactions.map(\.request.url)
    #expect(urls == [fixture.url + "/", fixture.url + "/", fixture.url + "/new"])
    #expect(try store.load("A/testTwo") == untouched)
    await fixture.upstream.stop()

    let strict = try await Setup(.replay, fixture)
    let again = try await strict.start("A/testOne")
    #expect(try await strict.request(fixture.url).body == "0")
    #expect(try await strict.request(fixture.url).body == "2")
    #expect(try await strict.request(fixture.url + "/new").body == "3")
    #expect(try await strict.end(again).unmatched.isEmpty)
    try await strict.stop()
    await fixture.cleanUp()
  }

  @Test func `record-missing keeps the recording of a failed test`() async throws {
    let fixture = try await fixture()
    let store = RecordingStore(directory: fixture.directory)
    let recorder = try await Setup(.record, fixture)
    try await recorder.finish(recorder.start())
    try await recorder.stop()
    let old = try store.load("LoginTests/testLogin")

    let player = try await Setup(.replay, fixture, policy: .recordMissing)
    let id = try await player.start()
    _ = try await player.request(fixture.url)
    try await player.finish(id, "failed")
    #expect(try store.load("LoginTests/testLogin") == old)
    #expect(await player.manager.runReport.misses.map(\.action) == [.recorded])
    try await player.stop()
    await fixture.cleanUp()
  }

  @Test func `only a passed test replaces its recording`() async throws {
    let fixture = try await fixture()
    let setup = try await Setup(.record, fixture)
    let store = RecordingStore(directory: fixture.directory)
    for result in ["passed", "failed", "skipped"] {
      let id = try await setup.start()
      _ = try await setup.request(fixture.url)
      try await setup.finish(id, result)
    }
    guard case let .response(response) = try store.load("LoginTests/testLogin")?.interactions.first?.outcome else {
      Issue.record("No recording")
      return
    }
    #expect(response.body == Data("0".utf8))
    try await setup.stop()
    await fixture.cleanUp()
  }

  @Test func `a test that never ended is discarded by the next one`() async throws {
    let fixture = try await fixture()
    let setup = try await Setup(.record, fixture)
    let first = try await setup.start("A/testOne")
    _ = try await setup.start("A/testTwo")
    #expect(try await setup.post("/\(first)/finish", "{}").status == 404)
    try await setup.stop()
    await fixture.cleanUp()
  }

  @Test func `a skipped test can start during replay`() async throws {
    let fixture = try await fixture()
    let recorder = try await Setup(.record, fixture)
    try await recorder.finish(recorder.start(), "skipped")
    try await recorder.stop()
    let player = try await Setup(.replay, fixture)
    _ = try await player.start()
    try await player.stop()
    await fixture.cleanUp()
  }

  @Test(arguments: [Mode.record, .replay]) func `a test that lost its proxy fails`(mode: Mode) async throws {
    let fixture = try await fixture()
    let store = RecordingStore(directory: fixture.directory)
    let old = Recording(test: "LoginTests/testLogin", recordedAt: Date(timeIntervalSince1970: 0), interactions: [])
    try store.save(old)
    let setup = try await Setup(mode, fixture)
    let id = try await setup.start()
    setup.simulators.isLost.withLock { $0 = true }
    let finish = try await setup.post("/\(id)/finish", "{}")
    #expect(finish.status == 500)
    #expect(finish.body.contains("network settings changed"))
    #expect(try await setup.post("/\(id)/result", #"{"result": "passed"}"#).status == 404)
    #expect(try store.load(old.test) == old)
    try await setup.stop()
    await fixture.cleanUp()
  }

  @Test func `a recording that cannot be written is remembered`() async throws {
    let fixture = try await fixture()
    let setup = try await Setup(.record, fixture)
    let id = try await setup.start("Blocked/testOne")
    try Data().write(to: fixture.directory.appending(path: "Blocked"))
    _ = try await setup.post("/\(id)/finish", "{}")
    #expect(try await setup.post("/\(id)/result", #"{"result": "passed"}"#).status == 500)
    #expect(await setup.manager.unsaved == ["Blocked/testOne"])
    try await setup.stop()
    await fixture.cleanUp()
  }

  @Test func `simulators do not share traffic`() async throws {
    let fixture = try await fixture()
    let setup = try await Setup(.record, fixture)
    let other = UUID().uuidString
    let first = try await setup.start("A/testOne")
    let second = try await setup.start("A/testTwo", udid: other)
    _ = try await setup.request(fixture.url + "/one")
    _ = try await setup.request(fixture.url + "/two", udid: other)
    for id in [first, second] {
      try await setup.finish(id)
    }
    let store = RecordingStore(directory: fixture.directory)
    #expect(try store.load("A/testOne")?.interactions.map(\.request.url) == [fixture.url + "/one"])
    #expect(try store.load("A/testTwo")?.interactions.map(\.request.url) == [fixture.url + "/two"])
    try await setup.stop()
    await fixture.cleanUp()
  }

  @Test func `mistakes get clear answers`() async throws {
    let fixture = try await fixture()
    let setup = try await Setup(.replay, fixture)
    let valid = #"{"udid": "\#(setup.udid)", "test": "A/testOne"}"#
    let missing = try await setup.post("", valid)
    #expect(missing.status == 404)
    #expect(missing.body.contains("No recording for A"))
    #expect(try await setup.post("", valid, type: "text/plain").status == 415)
    #expect(try await setup.post("", "{}").status == 400)
    #expect(try await setup.post("", #"{"udid": "booted", "test": "A/b"}"#).status == 500)
    #expect(try await setup.post("", #"{"udid": "\#(setup.udid)", "test": "../b"}"#).status == 500)
    try await setup.stop()
    await fixture.cleanUp()
  }
}
