import Foundation

/// Runs `body` while no other process, and no other thread, holds the lock on `file`. Creates it if needed.
public func withFileLock<T>(_ file: URL, _ body: () throws -> T) throws -> T {
  try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
  let descriptor = open(file.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
  guard descriptor >= 0 else { throw SimVCRError("Cannot open \(file.path): \(String(cString: strerror(errno)))") }
  // Closing it releases the lock.
  defer { close(descriptor) }
  while flock(descriptor, LOCK_EX) != 0 {
    guard errno == EINTR else { throw SimVCRError("Cannot lock \(file.path): \(String(cString: strerror(errno)))") }
  }
  return try body()
}
