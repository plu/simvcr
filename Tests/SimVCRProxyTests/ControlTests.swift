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

  func trust(certificate _: URL, udid _: String) {}

  func setProxy(port: Int, udid: String) {
    ports.withLock { $0[udid] = port }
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

  init(_ mode: Mode, _ fixture: Fixture) async throws {
    self.fixture = fixture
    manager = try SessionManager(
      mode: mode, store: RecordingStore(directory: fixture.directory), authority: fixture.proxyAuthority,
      client: fixture.upstreamClient(), control: simulators
    )
    server = ControlServer(manager: manager)
    base = try await "http://127.0.0.1:\(server.start(port: 0))/v1/sessions"
  }

  func post(_ path: String, _ body: String, type: String = "application/json") async throws -> Reply {
    try await http.send(base + path, .POST, headers: ["Content-Type": type], body: body)
  }

  func start(_ test: String = "LoginTests/testLogin", udid: String? = nil) async throws -> String {
    let reply = try await post("", #"{"udid": "\#(udid ?? self.udid)", "test": "\#(test)"}"#)
    let json = try JSONSerialization.jsonObject(with: Data(reply.body.utf8)) as? [String: String]
    #expect(reply.status == 201, "\(reply.body)")
    return try #require(json?["id"])
  }

  func request(_ url: String, udid: String? = nil) async throws -> Reply {
    let ports = simulators.ports.withLock { $0 }
    let port = try #require(ports[udid ?? self.udid])
    let app = fixture.app(proxyPort: port)
    let reply = try await app.send(url)
    try await app.shutdown()
    return reply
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

  @Test func `s are recorded and replayed separately`() async throws {
    let fixture = try await fixture()
    let recorder = try await Setup(.record, fixture)
    for test in ["A/testOne", "A/testTwo"] {
      let id = try await recorder.start(test)
      _ = try await recorder.request(fixture.url)
      #expect(try await recorder.post("/\(id)/finish", #"{"passed": true}"#).body == #"{"unmatched":[]}"#)
    }
    try await recorder.stop()
    await fixture.upstream.stop()

    let player = try await Setup(.replay, fixture)
    let id = try await player.start("A/testTwo")
    #expect(try await player.request(fixture.url).body == "1")
    #expect(try await player.request(fixture.url).status == 599)
    let finish = try await player.post("/\(id)/finish", #"{"passed": true}"#)
    let result = try JSONDecoder().decode(FinishResult.self, from: Data(finish.body.utf8))
    #expect(result.unmatched.map(\.reason) == ["the only recording is already used"])
    #expect(try await player.request(fixture.url).status == 503)
    try await player.stop()
    await fixture.cleanUp()
  }

  @Test func `a failed test keeps the old recording`() async throws {
    let fixture = try await fixture()
    let setup = try await Setup(.record, fixture)
    let store = RecordingStore(directory: fixture.directory)
    for passed in [true, false] {
      let id = try await setup.start()
      _ = try await setup.request(fixture.url)
      _ = try await setup.post("/\(id)/finish", #"{"passed": \#(passed)}"#)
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
    #expect(try await setup.post("/\(first)/finish", #"{"passed": true}"#).status == 404)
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
      _ = try await setup.post("/\(id)/finish", #"{"passed": true}"#)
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
