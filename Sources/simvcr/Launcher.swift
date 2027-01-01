import ArgumentParser
import Foundation
import SimVCRCore
import SimVCRProxy
import Synchronization

/// What launchd runs, see `LaunchAgent`.
struct Launcher: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    abstract: "Start simvcr for tests from Xcode. launchd runs this.", shouldDisplay: false
  )
  @Option(help: "The mise that knows the simvcr of each project.") var mise: String?

  func run() async throws {
    shortenLog()
    let directory = ServerDirectory(starter: Starter(mise: mise), log: log)
    let server = LauncherServer(directory: directory)
    try await server.start(socket: launchdSocket())
    log("The launcher has started")
    // Long enough for launchd, which delays the next start until 10 seconds after this one.
    var idleSince = ContinuousClock.now
    while ContinuousClock.now - idleSince < .seconds(60) {
      try await Task.sleep(for: .seconds(2))
      if await !directory.isIdle { idleSince = .now }
    }
    await server.stop()
    log("Nothing to do; the launcher ends until the next test")
  }

  private func launchdSocket() throws -> Int32 {
    // Replaced by the call, which only takes a pointer that is not null.
    var sockets = UnsafeMutablePointer<Int32>.allocate(capacity: 1)
    var count = 0
    let result = launch_activate_socket(LaunchAgent.socketName, &sockets, &count)
    guard result == 0, count > 0 else {
      let reason = String(cString: strerror(result))
      throw SimVCRError("Only launchd can start the launcher (\(reason)). Run: simvcr install")
    }
    defer { free(sockets) }
    return sockets[0]
  }

  private func shortenLog() {
    let path = LaunchAgent.logFile.path
    let size = try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int
    if let size, size > 10_000_000 { truncate(path, 0) }
  }
}

/// Finds and starts the simvcr of a project.
private struct Starter: ServerStarting {
  let mise: String?

  func executable(for source: URL) async -> URL {
    if let mise,
       let result = try? await run(mise, ["which", "simvcr"], directory: source, timeout: .seconds(10)),
       result.status == 0
    {
      let path = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
      if FileManager.default.isExecutableFile(atPath: path) { return URL(filePath: path) }
    }
    return Bundle.main.executableURL ?? URL(filePath: CommandLine.arguments[0])
  }

  func start(_ executable: URL) async throws -> any LaunchedServer {
    try await LaunchedSimVCR(executable)
  }
}

/// A simvcr that ends when its input closes, so also when the launcher is killed.
private final class LaunchedSimVCR: LaunchedServer {
  let port: Int
  private let input = Pipe()
  /// Kept open, because writing to a closed pipe would end simvcr.
  private let output = Pipe()
  private let exit = Exit()

  init(_ executable: URL) async throws {
    let process = Process()
    process.executableURL = executable
    process.arguments = ["replay", "--launched"]
    process.standardInput = input
    process.standardOutput = output
    process.terminationHandler = { [exit] _ in exit.happened() }
    try process.run()
    let timeout = DispatchWorkItem { killpg(process.processIdentifier, SIGKILL) }
    DispatchQueue.global().asyncAfter(deadline: .now() + 30, execute: timeout)
    let line = await readLine(output.fileHandleForReading)
    timeout.cancel()
    guard let port = line.flatMap(Int.init) else {
      try? input.fileHandleForWriting.close()
      throw SimVCRError(
        "\(executable.path) did not start. Update it if it is older than the launcher. Log: \(LaunchAgent.logFile.path)"
      )
    }
    self.port = port
  }

  func stop() {
    try? input.fileHandleForWriting.close()
  }

  func onExit(_ body: @escaping @Sendable () -> Void) {
    exit.notify(body)
  }
}

/// Calls back when a process has ended, even if that was before anyone asked.
private final class Exit: Sendable {
  private struct State {
    var hasHappened = false
    var callback: (@Sendable () -> Void)?
  }

  private let state = Mutex(State())

  func happened() {
    let callback = state.withLock { state in
      state.hasHappened = true
      return state.callback
    }
    callback?()
  }

  func notify(_ callback: @escaping @Sendable () -> Void) {
    let isLate = state.withLock { state in
      state.callback = callback
      return state.hasHappened
    }
    if isLate { callback() }
  }
}
