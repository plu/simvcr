import CryptoKit
import Foundation
import MachO
import SimVCRCore
import SimVCRProxy

/// Changes simulators through `simctl`.
actor Simctl: SimulatorControlling {
  /// `xcodebuild` keeps the clones it makes for parallel testing in a device set of their own.
  private static let testDevices = URL.libraryDirectory.appending(path: "Developer/XCTestDevices")

  private var deviceSets: [String: [String]] = [:]
  private var guest: String?

  func trust(certificate: URL, udid: String) async throws {
    try await simctl(udid, "keychain", udid, "add-root-cert", certificate.path)
  }

  func setProxy(port: Int, udid: String) async throws {
    try await simctl(udid, "spawn", udid, guestPath(), "set", "\(port)")
  }

  func clearProxy(udid: String) async throws {
    try await simctl(udid, "spawn", udid, guestPath(), "clear")
  }

  private func simctl(_ udid: String, _ arguments: String...) async throws {
    let result = try await run("/usr/bin/xcrun", ["simctl"] + deviceSet(of: udid) + arguments)
    guard result.status == 0 else {
      throw SimVCRError("simctl \(arguments[0]) failed for \(udid): \(result.errorOutput)")
    }
  }

  /// The arguments that make `simctl` find the simulator.
  private func deviceSet(of udid: String) async throws -> [String] {
    if let known = deviceSets[udid] { return known }
    for set in [[], ["--set", Self.testDevices.path]] {
      let result = try await run("/usr/bin/xcrun", ["simctl"] + set + ["list", "devices", "-j"])
      if result.status == 0, result.output.contains(udid) {
        deviceSets[udid] = set
        return set
      }
    }
    throw SimVCRError("There is no simulator \(udid)")
  }

  /// Unpacks the helper that is embedded in this executable (see Guest/).
  private func guestPath() throws -> String {
    if let guest { return guest }
    var size: UInt = 0
    let header = UnsafeRawPointer(_dyld_get_image_header(0)).assumingMemoryBound(to: mach_header_64.self)
    guard let bytes = getsectiondata(header, "__DATA", "__simvcr_guest", &size) else {
      throw SimVCRError("This simvcr was built without its simulator helper")
    }
    let data = Data(bytes: bytes, count: Int(size))
    let hash = SHA256.hash(data: data).prefix(8).map { String(format: "%02x", $0) }.joined()
    let directory = URL.cachesDirectory.appending(path: "simvcr")
    let file = directory.appending(path: "simvcr-guest-\(hash)")
    if (try? Data(contentsOf: file)) != data || !FileManager.default.isExecutableFile(atPath: file.path) {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      try data.write(to: file, options: .atomic)
      try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
    }
    guest = file.path
    return file.path
  }
}
