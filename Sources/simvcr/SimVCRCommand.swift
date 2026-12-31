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
    subcommands: [Record.self, Replay.self, Reset.self]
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
  static let configuration = CommandConfiguration(abstract: "Answer from the recordings, without any network.")
  @OptionGroup var options: ServeOptions

  func run() async throws {
    try await serve(.replay, options)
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
  @Option(help: "The folder with the recordings.", completion: .directory) var dir: String
  @Option(help: "The port the UI tests talk to.") var port = ControlServer.defaultPort
  @Argument(
    parsing: .postTerminator,
    help: "A command to run, such as xcodebuild test. Without one, simvcr runs until you press Ctrl-C."
  )
  var command: [String] = []
}

private let log: Log = { message in
  FileHandle.standardError.write(Data("simvcr: \(message)\n".utf8))
}

private func serve(_ mode: Mode, _ options: ServeOptions) async throws {
  let directory = URL(filePath: options.dir, directoryHint: .isDirectory).absoluteURL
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
      mode: mode, store: RecordingStore(directory: directory),
      authority: CertificateAuthority(directory: CertificateAuthority.defaultDirectory),
      client: client, control: Simctl(), log: log
    )
  } catch {
    try? await client.shutdown()
    throw error
  }
  let server = ControlServer(manager: manager)
  do {
    try await server.start(port: options.port)
  } catch {
    await manager.shutdown()
    throw SimVCRError("Cannot listen on port \(options.port): \(error)")
  }
  log("\(mode == .record ? "Recording to" : "Replaying from") \(directory.path), port \(options.port)")

  let signals = Signals()
  let status: Int32
  do {
    status = try await options.command.isEmpty ? signals.wait() : runWrapped(options, signals)
  } catch {
    await server.stop()
    await manager.shutdown()
    throw error
  }
  await server.stop()
  await manager.shutdown()
  if status != 0 { throw ExitCode(status) }
  let unsaved = await manager.unsaved
  if !unsaved.isEmpty { throw SimVCRError("Not saved: \(unsaved.joined(separator: ", "))") }
}

/// Runs the wrapped command with this terminal and returns its status.
private func runWrapped(_ options: ServeOptions, _ signals: Signals) async throws -> Int32 {
  let process = Process()
  process.executableURL = URL(filePath: "/usr/bin/env")
  process.arguments = options.command
  // xcodebuild passes TEST_RUNNER_X on to the test runner as X.
  process.environment = ProcessInfo.processInfo.environment
    .merging(["TEST_RUNNER_SIMVCR_PORT": "\(options.port)"]) { $1 }
  signals.forward(to: process)
  try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
    process.terminationHandler = { _ in continuation.resume() }
    do { try process.run() } catch { continuation.resume(throwing: error) }
  }
  // Like a shell: 128 plus the signal that ended it.
  return process.terminationReason == .uncaughtSignal ? 128 + process.terminationStatus : process.terminationStatus
}
