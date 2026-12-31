import Foundation
import zlib

/// Reads and writes `<directory>/<test>.json.gz`, one file per test.
public struct RecordingStore: Sendable {
  public let directory: URL

  public init(directory: URL) {
    self.directory = directory
  }

  /// The file for a test named like `LoginTests/testLogin`.
  public func file(for test: String) throws -> URL {
    let components = test.split(separator: "/", omittingEmptySubsequences: false)
    let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-. ()"))
    let isValid = components.allSatisfy { component in
      !component.isEmpty && !component.hasPrefix(".") && component.unicodeScalars.allSatisfy(allowed.contains)
    }
    guard isValid else { throw SimVCRError("Not a valid test name: \"\(test)\"") }
    return directory.appending(path: test + ".json.gz")
  }

  /// The recording of a test, or nil if there is none.
  public func load(_ test: String) throws -> Recording? {
    let file = try file(for: test)
    guard FileManager.default.fileExists(atPath: file.path) else { return nil }
    let recording: Recording
    do {
      let decoder = JSONDecoder()
      decoder.dateDecodingStrategy = .iso8601
      recording = try decoder.decode(Recording.self, from: Gzip.read(file))
    } catch {
      throw SimVCRError("Cannot read \(file.path): \(describe(error))")
    }
    guard recording.version == Recording.currentVersion else {
      throw SimVCRError("\(file.path) has format \(recording.version), this simvcr reads \(Recording.currentVersion)")
    }
    return recording
  }

  /// Replaces the test's recording in one step.
  public func save(_ recording: Recording) throws {
    let file = try file(for: recording.test)
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    let temporary = file.appendingPathExtension(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: temporary) }
    try Gzip.write(encoder.encode(recording), to: temporary)
    guard rename(temporary.path, file.path) == 0 else {
      throw SimVCRError("Cannot write \(file.path): \(String(cString: strerror(errno)))")
    }
  }
}

enum Gzip {
  static func read(_ file: URL) throws -> Data {
    guard let handle = gzopen(file.path, "rb") else { throw SimVCRError("cannot open the file") }
    defer { gzclose(handle) }
    var result = Data()
    var buffer = [UInt8](repeating: 0, count: 1 << 16)
    while true {
      let count = gzread(handle, &buffer, UInt32(buffer.count))
      if count > 0 { result.append(contentsOf: buffer[..<Int(count)]) }
      if count == 0 { break }
      if count < 0 { throw SimVCRError("the file is damaged") }
    }
    var status: Int32 = Z_OK
    _ = gzerror(handle, &status)
    // A truncated file ends early without a read error.
    guard status == Z_OK || status == Z_STREAM_END else { throw SimVCRError("the file is damaged") }
    return result
  }

  static func write(_ data: Data, to file: URL) throws {
    guard let handle = gzopen(file.path, "wb9") else { throw SimVCRError("Cannot create \(file.path)") }
    let chunkSize = 1 << 20
    var written = true
    for start in stride(from: 0, to: data.count, by: chunkSize) {
      let chunk = Array(data.dropFirst(start).prefix(chunkSize))
      written = written && gzwrite(handle, chunk, UInt32(chunk.count)) == Int32(chunk.count)
    }
    guard gzclose(handle) == Z_OK, written else { throw SimVCRError("Cannot write \(file.path)") }
  }
}
