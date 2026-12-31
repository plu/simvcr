import Foundation
import SimVCRCore

struct CommandResult {
  var status: Int32
  var output: String
  var errorOutput: String
}

/// Runs a program and collects its output.
func run(_ executable: String, _ arguments: [String]) async throws -> CommandResult {
  let process = Process()
  process.executableURL = URL(filePath: executable)
  process.arguments = arguments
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
      do { try process.run() } catch { continuation.resume(throwing: error) }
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

private func read(_ handle: FileHandle) async -> Data {
  await withCheckedContinuation { continuation in
    DispatchQueue.global().async { continuation.resume(returning: (try? handle.readToEnd()) ?? Data()) }
  }
}
