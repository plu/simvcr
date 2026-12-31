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
  /// `losses` is how often the proxy had been replaced when the current test started.
  private var holds: [String: (hold: ProxyHold, losses: Int)] = [:]

  func trust(certificate: URL, udid: String) async throws {
    try await simctl(udid, "keychain", udid, "add-root-cert", certificate.path)
  }

  func setProxy(port: Int, udid: String) async throws {
    // Fails if the simulator was restarted, which ends the helper.
    if let hold = holds[udid]?.hold, let losses = try? await hold.losses() {
      holds[udid] = (hold, losses)
      return
    }
    let arguments = try await ["simctl"] + deviceSet(of: udid) + ["spawn", udid, guestPath(), "hold", "\(port)"]
    let hold = try ProxyHold("/usr/bin/xcrun", arguments)
    holds[udid] = try await (hold, hold.start())
  }

  func proxyWasLost(udid: String) async -> Bool {
    guard let (hold, losses) = holds[udid] else { return true }
    return await (try? hold.losses()) != losses
  }

  func clearProxy(udid: String) async throws {
    if let hold = holds.removeValue(forKey: udid)?.hold, await hold.release() { return }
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
