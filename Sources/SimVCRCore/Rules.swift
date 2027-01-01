import Foundation

/// The settings in `simvcr.json`, next to the recordings. Every field is optional.
public struct Rules: Equatable, Sendable {
  public static let fileName = "simvcr.json"
  /// iOS talks to these on its own, whatever app is running.
  public static let defaultIgnoredHosts = [
    "*.apple.com", "*.apple", "*.apple.news", "*.icloud.com",
    "*.cdn-apple.com", "*.mzstatic.com", "*.apple-cloudkit.com",
    // Safari and web views check every page for phishing.
    "safebrowsing.googleapis.com",
  ]

  /// Query items left out when comparing requests.
  public var ignoreQueryItems: Set<String>
  /// JSON object keys and form fields, at any depth, left out when comparing request bodies.
  public var ignoreBodyFields: Set<String>
  /// Headers whose values are not saved, on top of the built-in ones. Lowercase.
  public var redactHeaders: Set<String>
  /// The only hosts that are saved, or nil for all. The others are not reported one by one.
  public var includeHosts: [String]?
  /// Hosts that are neither saved nor reported, even if they are included. `*.example.com` covers every subdomain.
  public var ignoreHosts: [String]
  /// Hosts whose images are saved without their content. Replay answers with a tiny image instead.
  public var placeholderImages: [String]

  /// What simvcr does with the requests to a host.
  public enum HostHandling: Equatable, Sendable {
    case record
    /// In `ignoreHosts`.
    case ignore
    /// Not in `includeHosts`. Not recorded either, but counted, so that new hosts show up.
    case exclude
  }

  public init(
    ignoreQueryItems: Set<String> = [],
    ignoreBodyFields: Set<String> = [],
    redactHeaders: Set<String> = [],
    includeHosts: [String]? = nil,
    ignoreHosts: [String] = Rules.defaultIgnoredHosts,
    placeholderImages: [String] = []
  ) {
    self.ignoreQueryItems = ignoreQueryItems
    self.ignoreBodyFields = ignoreBodyFields
    self.redactHeaders = Set(redactHeaders.map { $0.lowercased() })
    self.includeHosts = includeHosts?.map { $0.lowercased() }
    self.ignoreHosts = ignoreHosts.map { $0.lowercased() }
    self.placeholderImages = placeholderImages.map { $0.lowercased() }
  }

  public func handling(of host: String) -> HostHandling {
    if Self.matches(host, ignoreHosts) { return .ignore }
    if let includeHosts, !Self.matches(host, includeHosts) { return .exclude }
    return .record
  }

  public func ignores(host: String) -> Bool {
    handling(of: host) != .record
  }

  public func usesPlaceholderImages(host: String) -> Bool {
    Self.matches(host, placeholderImages)
  }

  /// `*` matches every host, `*.example.com` every subdomain of example.com.
  private static func matches(_ host: String, _ patterns: [String]) -> Bool {
    let host = host.lowercased()
    return patterns.contains { pattern in
      if pattern == "*" { return true }
      return pattern.hasPrefix("*.") ? host.hasSuffix(pattern.dropFirst()) : host == pattern
    }
  }

  /// Reads `simvcr.json` in `directory`. No file means the defaults; a broken one is an error.
  public static func load(from directory: URL) throws -> Rules {
    let file = directory.appending(path: fileName)
    guard FileManager.default.fileExists(atPath: file.path) else { return Rules() }
    do {
      let data = try Data(contentsOf: file)
      let known = Set(CodingKeys.allCases.map(\.rawValue))
      if let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
         let unknown = object.keys.sorted().first(where: { !known.contains($0) })
      {
        throw SimVCRError("unknown setting \"\(unknown)\"")
      }
      return try JSONDecoder().decode(Rules.self, from: data)
    } catch {
      throw SimVCRError("Cannot read \(file.path): \(describe(error))")
    }
  }
}

extension Rules: Decodable {
  private enum CodingKeys: String, CodingKey, CaseIterable {
    case ignoreQueryItems, ignoreBodyFields, redactHeaders, includeHosts, ignoreHosts, placeholderImages
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      ignoreQueryItems: container.decodeIfPresent(Set<String>.self, forKey: .ignoreQueryItems) ?? [],
      ignoreBodyFields: container.decodeIfPresent(Set<String>.self, forKey: .ignoreBodyFields) ?? [],
      redactHeaders: container.decodeIfPresent(Set<String>.self, forKey: .redactHeaders) ?? [],
      includeHosts: container.decodeIfPresent([String].self, forKey: .includeHosts),
      ignoreHosts: container.decodeIfPresent([String].self, forKey: .ignoreHosts) ?? Self.defaultIgnoredHosts,
      placeholderImages: container.decodeIfPresent([String].self, forKey: .placeholderImages) ?? []
    )
  }
}

/// An error whose message is meant for the person running the tests.
public struct SimVCRError: Error, Equatable, LocalizedError, CustomStringConvertible {
  public let description: String
  public var errorDescription: String? {
    description
  }

  public init(_ description: String) {
    self.description = description
  }
}

func describe(_ error: any Error) -> String {
  (error as? SimVCRError)?.description ?? (error as NSError).localizedDescription
}
