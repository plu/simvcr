import Foundation

/// Removes credentials from headers before they are saved. Bodies are left alone.
public struct Redactor: Sendable {
  public static let placeholder = "REDACTED"
  private static let builtIn: Set = ["authorization", "proxy-authorization", "cookie"]

  private let names: Set<String>

  public init(rules: Rules) {
    names = Self.builtIn.union(rules.redactHeaders)
  }

  public func redact(_ headers: [Header]) -> [Header] {
    headers.map { header in
      let name = header.name.lowercased()
      if names.contains(name) { return Header(header.name, Self.placeholder) }
      if name == "set-cookie" { return Header(header.name, Self.redact(cookie: header.value)) }
      return header
    }
  }

  /// `session=abc; Path=/` becomes `session=REDACTED; Path=/`, so the app still gets a cookie.
  private static func redact(cookie: String) -> String {
    let attributes = cookie.drop { $0 != ";" }
    let pair = cookie.prefix { $0 != ";" }
    guard let equals = pair.firstIndex(of: "=") else { return placeholder + attributes }
    return pair[...equals] + placeholder + attributes
  }
}
