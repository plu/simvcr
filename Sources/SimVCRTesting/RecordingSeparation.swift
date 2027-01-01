/// What gets recordings of its own, in a folder such as `ipad-ios26` inside the recordings folder.
public struct RecordingSeparation: OptionSet, Sendable {
  public let rawValue: Int

  public init(rawValue: Int) {
    self.rawValue = rawValue
  }

  /// iPhone and iPad.
  public static let device = Self(rawValue: 1)
  /// Each major version of iOS. Every version then has to be recorded.
  public static let iOSVersion = Self(rawValue: 2)

  /// Nil without any option. `environment` is that of the test runner.
  func folder(environment: [String: String]) -> String? {
    var parts: [String] = []
    if contains(.device) {
      parts.append(environment["SIMULATOR_MODEL_IDENTIFIER"]?.hasPrefix("iPad") == true ? "ipad" : "iphone")
    }
    if contains(.iOSVersion), let version = environment["SIMULATOR_RUNTIME_VERSION"] {
      parts.append("ios" + version.prefix { $0 != "." })
    }
    return parts.isEmpty ? nil : parts.joined(separator: "-")
  }
}
