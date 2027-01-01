import Foundation
import SimVCRCore

/// A simvcr that the launcher has started.
public protocol LaunchedServer: Sendable {
  var port: Int { get }
  /// Asks it to end. It then removes its proxies by itself.
  func stop()
  func onExit(_ body: @escaping @Sendable () -> Void)
}

/// Finds and starts simvcr.
public protocol ServerStarting: Sendable {
  /// The simvcr for a project. `source` is a folder inside it.
  func executable(for source: URL) async -> URL
  func start(_ executable: URL) async throws -> any LaunchedServer
}

/// Decides which simvcr serves a test run: the one in a terminal for its project, otherwise one that it starts.
public actor ServerDirectory {
  /// The project is in use by another simvcr.
  public struct Conflict: Error, CustomStringConvertible {
    public let description: String
  }

  private struct Launched {
    let id = UUID()
    let server: Task<any LaunchedServer, any Error>
    /// The test runners that use it, and where their source is.
    var runners: [Int32: String]
  }

  private struct Terminal {
    let port: Int
    let pid: Int32
    let watch: ProcessWatch
  }

  private let starter: any ServerStarting
  private let linger: Duration
  private let log: Log
  /// By the path of the executable.
  private var launched: [String: Launched] = [:]
  /// By the folder of the project.
  private var terminals: [String: Terminal] = [:]
  private var runners: [Int32: ProcessWatch] = [:]
  /// Requests that are still looking for their simvcr.
  private var searches = 0

  /// `linger` is how long a server stays after its last runner, for the next one.
  public init(starter: any ServerStarting, linger: Duration = .seconds(30), log: @escaping Log = { _ in }) {
    self.starter = starter
    self.linger = linger
    self.log = log
  }

  /// Whether the launcher has nothing to do and may end.
  public var isIdle: Bool {
    launched.isEmpty && terminals.isEmpty && searches == 0
  }

  /// The port of the simvcr for the tests that `runner` runs. `source` is the folder of their source file.
  public func port(source: String, runner: Int32) async throws -> Int {
    searches += 1
    defer { searches -= 1 }
    let source = Self.resolve(source)
    if let terminal = terminal(for: source) { return terminal.port }
    let executable = await starter.executable(for: URL(filePath: source))
    // One may have registered in the meantime.
    if let terminal = terminal(for: source) { return terminal.port }

    let entry = launched[executable.path] ?? launch(executable)
    // Before waiting, so that the server cannot end in the meantime.
    launched[executable.path]?.runners[runner] = source
    watch(runner)
    do {
      return try await entry.server.value.port
    } catch {
      remove(executable.path, id: entry.id)
      throw error
    }
  }

  /// Sends the tests inside a folder to a simvcr in a terminal until it ends. It may register again at any time.
  public func register(project: String, port: Int, pid: Int32) throws {
    let project = Self.resolve(project)
    if let terminal = terminals[project], terminal.pid != pid {
      throw Conflict(description: "Another simvcr already runs for \(project)")
    }
    let sources = launched.values.flatMap(\.runners.values)
    guard !sources.contains(where: { Self.contains(project, $0) }) else {
      throw Conflict(description: "Tests are running in \(project). Try again when they are done.")
    }
    if terminals[project]?.port == port { return }
    terminals[project] = Terminal(port: port, pid: pid, watch: ProcessWatch(pid: pid) { [weak self] in
      Task { await self?.terminalEnded(pid, project) }
    })
    log("The simvcr on port \(port) takes over \(project)")
  }

  /// The innermost project counts.
  private func terminal(for source: String) -> Terminal? {
    terminals.filter { Self.contains($0.key, source) }.max { $0.key.count < $1.key.count }?.value
  }

  private static func contains(_ folder: String, _ path: String) -> Bool {
    path == folder || path.hasPrefix(folder.hasSuffix("/") ? folder : folder + "/")
  }

  public func shutdown() async {
    for (key, entry) in launched {
      await stop(key, entry)
    }
    runners = [:]
    terminals = [:]
  }

  private func launch(_ executable: URL) -> Launched {
    let entry = Launched(server: Task { [starter] in try await starter.start(executable) }, runners: [:])
    launched[executable.path] = entry
    Task { [weak self, log] in
      guard let server = try? await entry.server.value else { return }
      log("Started \(executable.path) on port \(server.port)")
      server.onExit { [weak self] in
        Task { await self?.remove(executable.path, id: entry.id) }
      }
    }
    return entry
  }

  private func stop(_ key: String, _ entry: Launched) async {
    remove(key, id: entry.id)
    try? await entry.server.value.stop()
  }

  private func remove(_ key: String, id: UUID) {
    if launched[key]?.id == id { launched[key] = nil }
  }

  private func watch(_ runner: Int32) {
    guard runners[runner] == nil else { return }
    runners[runner] = ProcessWatch(pid: runner) { [weak self] in
      Task { await self?.runnerEnded(runner) }
    }
  }

  private func runnerEnded(_ runner: Int32) {
    runners[runner] = nil
    for (key, entry) in launched where entry.runners[runner] != nil {
      launched[key]?.runners[runner] = nil
      if entry.runners.count == 1 { stopLater(key, id: entry.id) }
    }
  }

  private func stopLater(_ key: String, id: UUID) {
    Task { [linger] in
      try? await Task.sleep(for: linger)
      // If another run has come and gone since, this ends it early, which only costs the next run a new start.
      guard let entry = launched[key], entry.id == id, entry.runners.isEmpty else { return }
      await stop(key, entry)
    }
  }

  private func terminalEnded(_ pid: Int32, _ project: String) {
    guard terminals[project]?.pid == pid else { return }
    terminals[project] = nil
    log("The simvcr in the terminal has ended for \(project)")
  }

  /// The same for every way to write a path. The folder itself may not exist yet.
  static func resolve(_ path: String) -> String {
    let url = URL(filePath: path).standardizedFileURL
    if let real = realpath(url.path, nil) {
      defer { free(real) }
      return String(cString: real)
    }
    guard url.path != "/" else { return url.path }
    let parent = resolve(url.deletingLastPathComponent().path)
    return URL(filePath: parent).appending(path: url.lastPathComponent).path
  }
}
