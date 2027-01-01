import Foundation
import SimVCRCore

struct CommandResult {
  var status: Int32
  var output: String
  var errorOutput: String
}

/// Runs a program and collects its output. Kills it after `timeout`.
func run(
  _ executable: String, _ arguments: [String], directory: URL? = nil, timeout: Duration? = nil
) async throws -> CommandResult {
  let process = Process()
  process.executableURL = URL(filePath: executable)
  process.arguments = arguments
  if let directory { process.currentDirectoryURL = directory }
  let output = Pipe()
  let errors = Pipe()
  process.standardInput = FileHandle.nullDevice
  process.standardOutput = output
  process.standardError = errors
  // Read while it runs: a full pipe would block the program.
  async let outputData = read(output.fileHandleForReading)
  async let errorData = read(errors.fileHandleForReading)
  do {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
      process.terminationHandler = { _ in continuation.resume() }
      do { try process.run() } catch { return continuation.resume(throwing: error) }
      guard let timeout else { return }
      DispatchQueue.global().asyncAfter(deadline: .now() + .seconds(Int(timeout.components.seconds))) {
        // The whole group: a child of the program would keep the output open.
        if process.isRunning { killpg(process.processIdentifier, SIGKILL) }
      }
    }
  } catch {
    try? output.fileHandleForWriting.close()
    try? errors.fileHandleForWriting.close()
    throw error
  }
  return await CommandResult(
    status: process.terminationStatus,
    output: String(decoding: outputData, as: UTF8.self),
    errorOutput: String(decoding: errorData, as: UTF8.self)
  )
}

/// The next line, or nil at the end.
func readLine(_ handle: FileHandle) async -> String? {
  await withCheckedContinuation { continuation in
    DispatchQueue.global().async {
      var line = Data()
      while let byte = try? handle.read(upToCount: 1), !byte.isEmpty {
        if byte == Data("\n".utf8) { return continuation.resume(returning: String(decoding: line, as: UTF8.self)) }
        line += byte
      }
      continuation.resume(returning: nil)
    }
  }
}

private func read(_ handle: FileHandle) async -> Data {
  await withCheckedContinuation { continuation in
    DispatchQueue.global().async { continuation.resume(returning: (try? handle.readToEnd()) ?? Data()) }
  }
}
