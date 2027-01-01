import Foundation
import SimVCRCore
import SimVCRProxy

/// The launch agent that `simvcr install` creates. launchd listens on the port and starts the launcher, which is a
/// copy of simvcr, when a UI test connects.
struct LaunchAgent {
  static let socketName = "Listener"
  static let logFile = URL.homeDirectory.appending(path: "Library/Logs/simvcr.log")

  let label: String
  let port: Int
  let directory: URL

  /// The environment variables are for the integration tests, which must not touch the real one.
  init(environment: [String: String] = ProcessInfo.processInfo.environment) {
    label = environment["SIMVCR_LAUNCHER_LABEL"] ?? "com.plunien.simvcr.launcher"
    port = environment["SIMVCR_LAUNCHER_PORT"].flatMap(Int.init) ?? LauncherServer.defaultPort
    directory = environment["SIMVCR_LAUNCHER_DIR"].map { URL(filePath: $0, directoryHint: .isDirectory) }
      ?? URL.applicationSupportDirectory.appending(path: "simvcr/bin", directoryHint: .isDirectory)
  }

  private var executable: URL {
    directory.appending(path: "simvcr")
  }

  private var propertyList: URL {
    URL.libraryDirectory.appending(path: "LaunchAgents/\(label).plist")
  }

  private var domain: String {
    "gui/\(getuid())"
  }

  func install() async throws {
    try copyExecutable()
    try await writePropertyList()
    _ = try await launchctl("bootout", "\(domain)/\(label)")
    // `bootout` returns before the old one is gone.
    let deadline = ContinuousClock.now + .seconds(5)
    var result = try await launchctl("bootstrap", domain, propertyList.path)
    while result.status != 0, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(200))
      result = try await launchctl("bootstrap", domain, propertyList.path)
    }
    guard result.status == 0 else {
      throw SimVCRError("launchd did not accept the launcher: \(result.errorOutput)")
    }
    // launchd does not say when it cannot listen.
    guard await LauncherClient(port: port).isRunning() else {
      throw SimVCRError("The launcher does not answer. Another program may use port \(port). Log: \(Self.logFile.path)")
    }
  }

  /// Returns false if there was nothing to remove.
  func uninstall() async throws -> Bool {
    let files = [propertyList, executable].filter { FileManager.default.fileExists(atPath: $0.path) }
    let wasLoaded = try await launchctl("bootout", "\(domain)/\(label)").status == 0
    for file in files {
      try FileManager.default.removeItem(at: file)
    }
    // Only if it is empty.
    rmdir(directory.path)
    return wasLoaded || !files.isEmpty
  }

  private func copyExecutable() throws {
    guard let source = Bundle.main.executableURL?.resolvingSymlinksInPath() else {
      throw SimVCRError("Cannot find simvcr itself")
    }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    // macOS kills a signed program whose file is overwritten, so the new file gets the name in one step.
    let temporary = directory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: temporary) }
    try FileManager.default.copyItem(at: source, to: temporary)
    guard rename(temporary.path, executable.path) == 0 else {
      throw SimVCRError("Cannot write \(executable.path): \(String(cString: strerror(errno)))")
    }
  }

  private func writePropertyList() async throws {
    var arguments = [executable.path, "launcher"]
    if let mise = await Self.findMise() { arguments += ["--mise", mise] }
    let content: [String: Any] = [
      "Label": label,
      "ProgramArguments": arguments,
      "Sockets": [Self.socketName: ["SockNodeName": "127.0.0.1", "SockServiceName": "\(port)"]],
      "StandardErrorPath": Self.logFile.path,
      // The simvcr that it started must live on for a moment to remove its proxies.
      "AbandonProcessGroup": true,
    ]
    for directory in [propertyList, Self.logFile].map({ $0.deletingLastPathComponent() }) {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    try PropertyListSerialization.data(fromPropertyList: content, format: .xml, options: 0)
      .write(to: propertyList, options: .atomic)
  }

  /// launchd starts programs without the `PATH` of a shell, so the launcher must know where mise is.
  private static func findMise() async -> String? {
    let found = try? await run("/usr/bin/which", ["mise"]).output.trimmingCharacters(in: .whitespacesAndNewlines)
    let usual = [".local/bin/mise"].map { URL.homeDirectory.appending(path: $0).path } + ["/opt/homebrew/bin/mise"]
    return ([found].compactMap(\.self) + usual).first { FileManager.default.isExecutableFile(atPath: $0) }
  }

  private func launchctl(_ arguments: String...) async throws -> CommandResult {
    try await run("/bin/launchctl", arguments)
  }
}
