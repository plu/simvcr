import ArgumentParser
import Foundation
import SimVCRCore
import SimVCRProxy

@main
struct SimVCRCommand: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "simvcr",
    abstract: "Records the network traffic of UI tests in the iOS Simulator and replays it offline.",
    version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown",
    subcommands: [Record.self, Replay.self, Install.self, Uninstall.self, Reset.self, Launcher.self]
  )
}

struct Record: AsyncParsableCommand {
  static let configuration = CommandConfiguration(abstract: "Record every test that passes.")
  @OptionGroup var options: ServeOptions

  func run() async throws {
    try await serve(.record, options)
  }
}

struct Replay: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    abstract: "Answer from the recordings, without any network.",
    discussion: """
    A request without a recorded response is answered as if the app were offline, and listed at the end. Use \
    --strict to fail its test instead, or --record-missing to add it to the recording.
    """
  )
  @Flag(help: "Fail a test that makes a request without a recorded response.") var strict = false
  @Flag(help: """
  Pass requests without a recorded response to the real server, and add them to the recording if the test passes.
  """)
  var recordMissing = false
  @OptionGroup var options: ServeOptions

  func validate() throws {
    if strict, recordMissing { throw ValidationError("Use either --strict or --record-missing.") }
  }

  func run() async throws {
    try await serve(.replay, options, policy: strict ? .strict : recordMissing ? .recordMissing : .lenient)
  }
}

struct Install: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    abstract: "Let tests from Xcode start simvcr by themselves. Needed once per Mac."
  )

  func run() async throws {
    try await LaunchAgent().install()
    log("Installed. Tests from Xcode now replay. To record them, run simvcr record in your project.")
  }
}

struct Uninstall: AsyncParsableCommand {
  static let configuration = CommandConfiguration(abstract: "Undo simvcr install.")

  func run() async throws {
    try await log(LaunchAgent().uninstall() ? "Uninstalled" : "It was not installed")
  }
}

struct Reset: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    abstract: "Remove the proxy from a simulator, in case simvcr was killed before it could."
  )
  @Argument(help: "The simulator's ID.") var udid: String

  func run() async throws {
    try await Simctl().clearProxy(udid: udid.uppercased())
  }
}

struct ServeOptions: ParsableArguments {
  /// Only to say what replaced it.
  @Option(help: .hidden) var dir: String?
  @Option(help: """
  The port the UI tests talk to. The default is a free one that they learn by themselves. With this option and \
  without a command, they must set SIMVCR_PORT.
  """)
  var port: Int?
  /// For the launcher: says the port on standard output and ends when standard input closes.
  @Flag(help: .hidden) var launched = false
  @Argument(
    parsing: .postTerminator,
    help: """
    A command to run, such as xcodebuild test. Without one, simvcr serves tests from Xcode until you press Ctrl-C.
    """
  )
  var command: [String] = []

  func validate() throws {
    guard dir == nil else {
      throw ValidationError("""
      --dir is gone, because the tests say where their recordings are. The default is Recordings next to the file \
      that calls SimVCR.start. For another folder, use SimVCR.start(for: self, recordings: "…").
      """)
    }
  }
}

/// Without a terminal, the time tells which test run a line belongs to.
private let isInBackground = CommandLine.arguments.dropFirst().first == "launcher"
  || CommandLine.arguments.contains("--launched")

let log: Log = { message in
  let time = isInBackground ? Date.now.formatted(.iso8601) + " " : ""
  FileHandle.standardError.write(Data("\(time)simvcr: \(message)\n".utf8))
}

private func serve(_ mode: Mode, _ options: ServeOptions, policy: ReplayPolicy = .lenient) async throws {
  let environment = ProcessInfo.processInfo.environment
  // For servers that only this Mac can reach. The integration tests use both.
  let hosts = (environment["SIMVCR_HOSTS"] ?? "").split(separator: ",")
    .map { $0.split(separator: "=").map(String.init) }
  guard hosts.allSatisfy({ $0.count == 2 }) else {
    throw ValidationError("SIMVCR_HOSTS must look like api.example.com=127.0.0.1,other.example.com=10.0.0.1")
  }
  let client = UpstreamClient.make(
    extraCertificates: environment["SIMVCR_EXTRA_CA"],
    hosts: Dictionary(hosts.map { ($0[0], $0[1]) }, uniquingKeysWith: { $1 })
  )
  let manager: SessionManager
  do {
    manager = try SessionManager(
      mode: mode, policy: policy, authority: CertificateAuthority(directory: CertificateAuthority.defaultDirectory),
      client: client, control: Simctl(), log: log
    )
  } catch {
    try? await client.shutdown()
    throw error
  }
  let server = ControlServer(manager: manager)
  let port: Int
  do {
    port = try await server.start(port: options.port ?? 0)
  } catch {
    await manager.shutdown()
    throw SimVCRError("Cannot listen on port \(options.port ?? 0): \(error)")
  }

  let status: Int32
  do {
    if options.command.isEmpty, options.port == nil, !options.launched {
      status = try await serveXcode(mode, policy, port: port)
    } else {
      log("\(describe(mode, policy)) on port \(port)")
      status = try await serveKnownPort(options, port: port)
    }
  } catch {
    await server.stop()
    await manager.shutdown()
    throw error
  }
  await server.stop()
  await manager.shutdown()
  await summarize(manager.runReport)
  if status != 0 { throw ExitCode(status) }
  let unsaved = await manager.unsaved
  if !unsaved.isEmpty { throw SimVCRError("Not saved: \(unsaved.joined(separator: ", "))") }
}

/// Serves the tests that the launcher sends, until Ctrl-C.
private func serveXcode(_ mode: Mode, _ policy: ReplayPolicy, port: Int) async throws -> Int32 {
  let project = currentProject()
  let registration = try await Registration(project: project, port: port, log: log)
  defer { registration.cancel() }
  let signals = Signals()
  log(mode == .record
    ? "Recording is on for tests in \(project.path). Press Ctrl-C to go back to replay."
    : "\(describe(mode, policy)) for tests in \(project.path). Press Ctrl-C to stop.")
  let status = await signals.wait()
  if mode == .record { log("Recording is off.") }
  return status
}

/// The Git repository that contains the current folder, or the folder itself.
private func currentProject() -> URL {
  let current = URL(filePath: FileManager.default.currentDirectoryPath, directoryHint: .isDirectory)
  var folder = current
  while folder.path != "/" {
    // A file in worktrees and submodules.
    if FileManager.default.fileExists(atPath: folder.appending(path: ".git").path) { return folder }
    folder.deleteLastPathComponent()
  }
  return current
}

private func serveKnownPort(_ options: ServeOptions, port: Int) async throws -> Int32 {
  let signals = Signals()
  if options.launched {
    FileHandle.standardOutput.write(Data("\(port)\n".utf8))
    signals.followInput()
  }
  return try await options.command.isEmpty ? signals.wait() : runWrapped(options.command, port: port, signals)
}

private func describe(_ mode: Mode, _ policy: ReplayPolicy) -> String {
  switch (mode, policy) {
  case (.record, _): "Recording"
  case (.replay, .lenient): "Replaying"
  case (.replay, .strict): "Strictly replaying"
  case (.replay, .recordMissing): "Replaying and recording what is missing"
  }
}

/// Prints what happened to requests without a recording, and on GitHub Actions adds it to the job summary.
private func summarize(_ report: RunReport) {
  for line in report.lines {
    log(line)
  }
  let environment = ProcessInfo.processInfo.environment
  guard environment["GITHUB_ACTIONS"] == "true", !report.tests.isEmpty else { return }
  GitHubActions.annotate(report)
  if let file = environment["GITHUB_STEP_SUMMARY"], !file.isEmpty {
    do {
      try GitHubActions.append(report.markdown(), to: URL(filePath: file))
    } catch {
      log("Cannot write the job summary: \(error)")
    }
  }
}

/// Runs the wrapped command with this terminal and returns its status.
private func runWrapped(_ command: [String], port: Int, _ signals: Signals) async throws -> Int32 {
  let process = Process()
  process.executableURL = URL(filePath: "/usr/bin/env")
  process.arguments = command
  // xcodebuild passes TEST_RUNNER_X on to the test runner as X.
  process.environment = ProcessInfo.processInfo.environment
    .merging(["TEST_RUNNER_SIMVCR_PORT": "\(port)"]) { $1 }
  signals.forward(to: process)
  try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
    process.terminationHandler = { _ in continuation.resume() }
    do { try process.run() } catch { continuation.resume(throwing: error) }
  }
  // Like a shell: 128 plus the signal that ended it.
  return process.terminationReason == .uncaughtSignal ? 128 + process.terminationStatus : process.terminationStatus
}
