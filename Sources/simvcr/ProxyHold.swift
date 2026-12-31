import Foundation
import SimVCRCore

/// The helper that runs in a simulator and keeps its proxy set (see Guest/). It removes the proxy when its input
/// closes, so also when simvcr is killed.
final class ProxyHold: @unchecked Sendable {
  // Used on `queue` only, where waiting for the helper blocks nothing else.
  private let queue = DispatchQueue(label: "simvcr.proxy-hold")
  private let process = Process()
  private let input = Pipe()
  private let output = Pipe()
  private let errors = Pipe()

  init(_ executable: String, _ arguments: [String]) throws {
    process.executableURL = URL(filePath: executable)
    process.arguments = arguments
    process.standardInput = input
    process.standardOutput = output
    process.standardError = errors
    // Writing to a helper that is gone must be an error, not a signal that ends simvcr.
    _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
    try process.run()
  }

  /// Returns once the proxy is set, with the number of losses.
  func start() async throws -> Int {
    try await onQueue { [self] in
      if let losses = readLine().flatMap(Int.init) { return losses }
      let message = (try? errors.fileHandleForReading.readToEnd()).map { String(decoding: $0, as: UTF8.self) }
      throw SimVCRError("Cannot set the simulator's proxy: \(message ?? "no answer")")
    }
  }

  /// Checks the proxy, sets it again if needed and returns how often it has been lost.
  func losses() async throws -> Int {
    try await onQueue { [self] in
      try input.fileHandleForWriting.write(contentsOf: Data("\n".utf8))
      guard let losses = readLine().flatMap(Int.init) else { throw SimVCRError("The simulator's proxy is gone") }
      return losses
    }
  }

  /// Removes the proxy. Returns false if the helper could not do it.
  func release() async -> Bool {
    let isDone = try? await onQueue { [self] in
      try input.fileHandleForWriting.close()
      return readLine() == "done"
    }
    return isDone ?? false
  }

  private func onQueue<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
      queue.async { continuation.resume(with: Result(catching: body)) }
    }
  }

  /// The next line, or nil if the helper has ended.
  private func readLine() -> String? {
    var line = Data()
    while let byte = try? output.fileHandleForReading.read(upToCount: 1), !byte.isEmpty {
      if byte == Data("\n".utf8) { return String(decoding: line, as: UTF8.self) }
      line += byte
    }
    return nil
  }
}
