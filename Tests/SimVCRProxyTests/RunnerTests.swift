import Foundation
@testable import SimVCRProxy
import Testing

/// What happens when the test runner ends, and who may talk to the control server.
struct RunnerTests {
  private func setUp() async throws -> Setup {
    try await Setup(.record, Fixture { _, response, _ in response.send(status: 200) })
  }

  private func tearDown(_ setup: Setup) async throws {
    try await setup.stop()
    await setup.fixture.cleanUp()
  }

  @Test func `a runner that ends mid-test gives the simulator its connection back`() async throws {
    let setup = try await setUp()
    let runner = try sleeper()
    let id = try await setup.start(pid: runner.processIdentifier)
    #expect(setup.simulators.ports.withLock { !$0.isEmpty })
    runner.terminate()
    #expect(await eventually { setup.simulators.ports.withLock { $0.isEmpty } })
    #expect(try await setup.post("/\(id)/finish", "{}").status == 404)
    try await tearDown(setup)
  }

  @Test func `a recording that waits for its result is dropped with its runner`() async throws {
    let setup = try await setUp()
    let runner = try sleeper()
    let id = try await setup.start(pid: runner.processIdentifier)
    #expect(try await setup.post("/\(id)/finish", "{}").status == 200)
    runner.terminate()
    #expect(await eventually { setup.simulators.ports.withLock { $0.isEmpty } })
    #expect(try await setup.post("/\(id)/result", #"{"result": "passed"}"#).status == 404)
    try await tearDown(setup)
  }

  @Test func `the end of an old runner leaves the next one alone`() async throws {
    let setup = try await setUp()
    let old = try sleeper()
    let new = try sleeper()
    defer { new.terminate() }
    _ = try await setup.start("A/testOne", pid: old.processIdentifier)
    let id = try await setup.start("A/testTwo", pid: new.processIdentifier)
    old.terminate()
    try await Task.sleep(for: .milliseconds(500))
    #expect(setup.simulators.calls.withLock { $0 } == ["set", "set"])
    #expect(try await setup.post("/\(id)/finish", "{}").status == 200)
    try await tearDown(setup)
  }

  @Test func `a start waits for the clean-up of the old runner`() async throws {
    let setup = try await setUp()
    setup.simulators.clearDuration.withLock { $0 = .milliseconds(300) }
    let old = try sleeper()
    _ = try await setup.start("A/testOne", pid: old.processIdentifier)
    old.terminate()
    #expect(await eventually { setup.simulators.calls.withLock { $0.last == "clear" } })
    _ = try await setup.start("A/testTwo")
    #expect(setup.simulators.calls.withLock { $0 } == ["set", "clear", "clear done", "set"])
    try await tearDown(setup)
  }

  @Test func `a runner that is already gone leaves no proxy behind`() async throws {
    let setup = try await setUp()
    let runner = try sleeper()
    runner.terminate()
    runner.waitUntilExit()
    _ = try await setup.post("", setup.body("A/testOne", pid: runner.processIdentifier))
    #expect(await eventually { setup.simulators.ports.withLock { $0.isEmpty } })
    try await tearDown(setup)
  }

  @Test func `a runner that ends while the proxy is being set leaves no proxy behind`() async throws {
    let setup = try await setUp()
    setup.simulators.setDuration.withLock { $0 = .milliseconds(400) }
    let runner = try sleeper()
    async let reply = setup.post("", setup.body("A/testOne", pid: runner.processIdentifier))
    #expect(await eventually { setup.simulators.calls.withLock { $0 == ["set"] } })
    runner.terminate()
    #expect(try await reply.status == 500)
    #expect(await eventually { setup.simulators.ports.withLock { $0.isEmpty } })
    try await tearDown(setup)
  }

  @Test func `another protocol is refused and says what to update`() async throws {
    let setup = try await setUp()
    let missing = try await setup.post("", setup.body("A/testOne", version: nil))
    #expect(missing.status == 409)
    #expect(missing.body.contains("Update the SimVCRTesting package"))
    let newer = try await setup.post("", setup.body("A/testOne", version: 2))
    #expect(newer.status == 409)
    #expect(newer.body.contains("Update simvcr"))
    try await tearDown(setup)
  }

  @Test func `requests that a web page could send are refused`() async throws {
    let setup = try await setUp()
    let body = setup.body("A/testOne")
    #expect(try await setup.post("", body, type: "text/plain").status == 415)
    #expect(try await setup.post("", body, host: "evil.test:8973").status == 403)
    #expect(try await setup.post("", body, host: "127.0.0.1:8973").status == 201)
    try await tearDown(setup)
  }

  @Test func `both sides speak the same protocol`() {
    #expect(HelperProtocol.version == SimVCRProtocol.version)
  }
}
