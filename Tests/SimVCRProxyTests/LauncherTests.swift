import AsyncHTTPClient
import Foundation
import NIOPosix
import SimVCRCore
@testable import SimVCRProxy
import Synchronization
import Testing

private final class FakeServer: LaunchedServer {
  private struct Exit {
    var hasHappened = false
    var callback: (@Sendable () -> Void)?
  }

  let port: Int
  let isStopped = Mutex(false)
  private let state = Mutex(Exit())

  init(port: Int) {
    self.port = port
  }

  func stop() {
    isStopped.withLock { $0 = true }
  }

  func onExit(_ body: @escaping @Sendable () -> Void) {
    let isLate = state.withLock { state in
      state.callback = body
      return state.hasHappened
    }
    if isLate { body() }
  }

  /// Also counts if `onExit` comes later, as with a real process.
  func exit() {
    let callback = state.withLock { state in
      state.hasHappened = true
      return state.callback
    }
    callback?()
  }
}

private final class FakeStarter: ServerStarting {
  let executablePath = Mutex("/v1/simvcr")
  let started = Mutex<[FakeServer]>([])
  let failure = Mutex<String?>(nil)

  func executable(for _: URL) async -> URL {
    await Task.yield()
    return URL(filePath: executablePath.withLock { $0 })
  }

  func start(_: URL) async throws -> any LaunchedServer {
    try? await Task.sleep(for: .milliseconds(50))
    if let failure = failure.withLock({ $0 }) { throw SimVCRError(failure) }
    return started.withLock { started in
      started.append(FakeServer(port: 50001 + started.count))
      return started[started.count - 1]
    }
  }

  var servers: [FakeServer] {
    started.withLock { $0 }
  }
}

struct LauncherTests {
  private let starter = FakeStarter()
  private let directory: ServerDirectory

  init() {
    directory = ServerDirectory(starter: starter, linger: .milliseconds(200))
  }

  private func port(_ source: String = "/a/UITests", runner: Int32 = getpid()) async throws -> Int {
    try await directory.port(source: source, runner: runner)
  }

  @Test func `simulators that ask at once share one server`() async throws {
    let ports = try await withThrowingTaskGroup(of: Int.self) { group in
      for _ in 0 ..< 4 {
        group.addTask { try await port() }
      }
      return try await group.reduce(into: []) { $0.append($1) }
    }
    #expect(ports == [50001, 50001, 50001, 50001])
    #expect(starter.servers.count == 1)
  }

  @Test func `projects share a server unless they use another version`() async throws {
    #expect(try await port("/a/UITests") == 50001)
    #expect(try await port("/b/UITests") == 50001)
    starter.executablePath.withLock { $0 = "/v2/simvcr" }
    #expect(try await port("/a/UITests") == 50002)
    #expect(try await port("/a/UITests") == 50002)
  }

  @Test func `a terminal gets the tests inside its project only`() async throws {
    let inner = try sleeper()
    defer { inner.terminate() }
    try await directory.register(project: "/a", port: 40000, pid: getpid())
    try await directory.register(project: "/a/Packages/Inner", port: 40001, pid: inner.processIdentifier)
    #expect(try await port("/a") == 40000)
    #expect(try await port("/a/Packages/UITests") == 40000)
    #expect(try await port("/a/Packages/Inner/UITests") == 40001)
    #expect(try await port("/ab/UITests") == 50001)
  }

  @Test func `a registered terminal wins, until it ends`() async throws {
    let terminal = try sleeper()
    try await directory.register(project: "/a", port: 40000, pid: terminal.processIdentifier)
    #expect(try await port() == 40000)
    #expect(try await port("/b/UITests") == 50001)
    #expect(await !directory.isIdle)
    terminal.terminate()
    #expect(await eventually { await (try? port()) == 50001 })
  }

  @Test func `registering again is fine, a second terminal is refused`() async throws {
    let other = try sleeper()
    defer { other.terminate() }
    try await directory.register(project: "/a", port: 40000, pid: getpid())
    try await directory.register(project: "/a", port: 40000, pid: getpid())
    await #expect {
      try await directory.register(project: "/a", port: 40001, pid: other.processIdentifier)
    } throws: { "\($0)".contains("already") }
    #expect(try await port() == 40000)
  }

  @Test func `a terminal is refused while tests of its project run`() async throws {
    _ = try await port()
    await #expect {
      try await directory.register(project: "/a", port: 40000, pid: getpid())
    } throws: { "\($0)".contains("Tests are running") }
    try await directory.register(project: "/b", port: 40000, pid: getpid())
  }

  @Test func `a terminal is accepted once the tests are done`() async throws {
    let directory = ServerDirectory(starter: starter, linger: .seconds(60))
    let runner = try sleeper()
    _ = try await directory.port(source: "/a", runner: runner.processIdentifier)
    runner.terminate()
    #expect(await eventually {
      await (try? directory.register(project: "/a", port: 40000, pid: getpid())) != nil
    })
    #expect(try await directory.port(source: "/a", runner: getpid()) == 40000)
  }

  @Test func `a server stops after its last runner`() async throws {
    let first = try sleeper()
    let second = try sleeper()
    _ = try await port(runner: first.processIdentifier)
    _ = try await port(runner: second.processIdentifier)
    first.terminate()
    try await Task.sleep(for: .milliseconds(500))
    #expect(!starter.servers[0].isStopped.withLock { $0 })
    second.terminate()
    #expect(await eventually { starter.servers[0].isStopped.withLock { $0 } })
    #expect(await directory.isIdle)
  }

  @Test func `a new runner keeps a lingering server`() async throws {
    let directory = ServerDirectory(starter: starter, linger: .milliseconds(600))
    let runner = try sleeper()
    _ = try await directory.port(source: "/a", runner: runner.processIdentifier)
    runner.terminate()
    try await Task.sleep(for: .milliseconds(200))
    #expect(try await directory.port(source: "/a", runner: getpid()) == 50001)
    try await Task.sleep(for: .milliseconds(800))
    #expect(!starter.servers[0].isStopped.withLock { $0 })
  }

  @Test func `a server that exits is started again`() async throws {
    #expect(try await port() == 50001)
    starter.servers[0].exit()
    #expect(await eventually { await (try? port()) == 50002 })
  }

  @Test func `paths are compared resolved`() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "simvcr-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let app = root.appending(path: "My App")
    try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: root.appending(path: "link"), withDestinationURL: app)
    // The folder itself does not exist yet.
    try await directory.register(project: root.path + "/link/Project/", port: 40000, pid: getpid())
    #expect(try await port(app.path + "/Project/UITests") == 40000)
    #expect(try await port(app.path + "/../My App/./Project") == 40000)
    try FileManager.default.createDirectory(at: app.appending(path: "Project"), withIntermediateDirectories: true)
    #expect(try await port(root.path + "/link/Project") == 40000)
    #expect(try await port(root.path + "/link") == 50001)
  }

  @Test func `a failed start reaches the test and is tried again`() async throws {
    starter.failure.withLock { $0 = "did not start" }
    await #expect { try await port() } throws: { "\($0)".contains("did not start") }
    #expect(await directory.isIdle)
    starter.failure.withLock { $0 = nil }
    #expect(try await port() == 50001)
  }

  @Test func `shutting down stops every server`() async throws {
    _ = try await port()
    await directory.shutdown()
    #expect(starter.servers[0].isStopped.withLock { $0 })
  }

  @Test func `s and terminals reach it over HTTP, on a socket that is already bound`() async throws {
    let descriptor = socket(AF_INET, SOCK_STREAM, 0)
    var address = sockaddr_in()
    address.sin_family = sa_family_t(AF_INET)
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    var size = socklen_t(MemoryLayout<sockaddr_in>.size)
    let bound = withUnsafeMutablePointer(to: &address) { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.bind(descriptor, $0, size) == 0 && listen(descriptor, 16) == 0 && getsockname(descriptor, $0, &size) == 0
      }
    }
    #expect(bound)
    let server = LauncherServer(directory: directory)
    try await server.start(socket: descriptor)
    let http = HTTPClient(eventLoopGroupProvider: .shared(MultiThreadedEventLoopGroup.singleton))
    let base = "http://127.0.0.1:\(UInt16(bigEndian: address.sin_port))/v1"
    func post(_ path: String, _ body: String, host: String = "127.0.0.1") async throws -> Reply {
      try await http.send(base + path, .POST, headers: ["Content-Type": "application/json", "Host": host], body: body)
    }

    let ask = #"{"protocol": 1, "source": "/a", "pid": \#(getpid())}"#
    let reply = try await post("/servers", ask)
    #expect(reply.status == 200)
    #expect(try JSONDecoder().decode([String: Int].self, from: Data(reply.body.utf8)) == ["protocol": 1, "port": 50001])
    let refused = #"{"protocol": 1, "project": "/a", "port": 40000, "pid": \#(getpid())}"#
    #expect(try await post("/registrations", refused).status == 409)
    let registration = refused.replacingOccurrences(of: "/a", with: "/b")
    #expect(try await post("/registrations", registration).status == 200)
    let newer = try await post("/servers", ask.replacingOccurrences(of: ": 1,", with: ": 2,"))
    #expect(newer.status == 409)
    #expect(newer.body.contains("Run: simvcr install"))
    #expect(try await post("/servers", #"{"protocol": 1}"#).status == 400)
    #expect(try await post("/servers", ask, host: "evil.test").status == 403)
    starter.failure.withLock { $0 = "did not start" }
    starter.executablePath.withLock { $0 = "/v2/simvcr" }
    let failed = try await post("/servers", ask.replacingOccurrences(of: "/a", with: "/c"))
    #expect(failed.status == 500)
    #expect(failed.body.contains("did not start"))
    // What a helper from before the launcher sends.
    let old = try await post("/sessions", #"{"udid": "x", "test": "A/b"}"#)
    #expect(old.status == 404)
    #expect(old.body.contains("Update the SimVCRTesting package"))
    await server.stop()
    try await http.shutdown()
  }
}
