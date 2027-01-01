import AsyncHTTPClient
import Foundation
import NIOHTTP1
import NIOPosix
import SimVCRCore
@testable import SimVCRProxy
import Synchronization
import Testing

final class FakeSimulators: SimulatorControlling {
  let ports = Mutex<[String: Int]>([:])
  let isLost = Mutex(false)
  let calls = Mutex<[String]>([])
  let setDuration = Mutex(Duration.zero)
  let clearDuration = Mutex(Duration.zero)

  func trust(certificate _: URL, udid _: String) {}

  func setProxy(port: Int, udid: String) async {
    calls.withLock { $0.append("set") }
    try? await Task.sleep(for: setDuration.withLock { $0 })
    ports.withLock { $0[udid] = port }
  }

  func proxyWasLost(udid _: String) -> Bool {
    isLost.withLock { $0 }
  }

  func clearProxy(udid: String) async {
    calls.withLock { $0.append("clear") }
    try? await Task.sleep(for: clearDuration.withLock { $0 })
    calls.withLock { $0.append("clear done") }
    ports.withLock { $0[udid] = nil }
  }
}

/// Talks to the control server over HTTP, like the UI test helper.
struct Setup {
  let fixture: Fixture
  let simulators = FakeSimulators()
  let manager: SessionManager
  let server: ControlServer
  let http = HTTPClient(eventLoopGroupProvider: .shared(MultiThreadedEventLoopGroup.singleton))
  let base: String
  let udid = UUID().uuidString

  init(_ mode: Mode, _ fixture: Fixture, policy: ReplayPolicy = .strict) async throws {
    self.fixture = fixture
    manager = SessionManager(
      mode: mode, policy: policy, authority: fixture.proxyAuthority, client: fixture.upstreamClient(),
      control: simulators
    )
    server = ControlServer(manager: manager)
    base = try await "http://127.0.0.1:\(server.start(port: 0))/v1/sessions"
  }

  func post(
    _ path: String, _ body: String, type: String = "application/json", host: String = "127.0.0.1"
  ) async throws -> Reply {
    try await http.send(base + path, .POST, headers: ["Content-Type": type, "Host": host], body: body)
  }

  func body(
    _ test: String, udid: String? = nil, pid: Int32 = getpid(), version: Int? = 1, directory: String? = nil
  ) -> String {
    let version = version.map { #""protocol": \#($0), "# } ?? ""
    let directory = directory ?? fixture.directory.path
    return #"""
    {\#(version)"directory": "\#(directory)", "pid": \#(pid), "udid": "\#(udid ?? self.udid)", "test": "\#(test)"}
    """#
  }

  func start(
    _ test: String = "LoginTests/testLogin", udid: String? = nil, pid: Int32 = getpid()
  ) async throws -> String {
    try await startSession(test, udid: udid, pid: pid).id
  }

  func startSession(
    _ test: String, udid: String? = nil, pid: Int32 = getpid()
  ) async throws -> (id: String, mode: String) {
    let reply = try await post("", body(test, udid: udid, pid: pid))
    let json = try JSONSerialization.jsonObject(with: Data(reply.body.utf8)) as? [String: Any]
    #expect(reply.status == 201, "\(reply.body)")
    #expect(json?["protocol"] as? Int == 1)
    return try (#require(json?["id"] as? String), #require(json?["mode"] as? String))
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

/// A process that stands for a test runner.
func sleeper() throws -> Process {
  let process = Process()
  process.executableURL = URL(filePath: "/bin/sleep")
  process.arguments = ["60"]
  try process.run()
  return process
}

/// Waits until `condition` is true, for at most 5 seconds.
func eventually(_ condition: () async -> Bool) async -> Bool {
  for _ in 0 ..< 250 {
    if await condition() { return true }
    try? await Task.sleep(for: .milliseconds(20))
  }
  return false
}
