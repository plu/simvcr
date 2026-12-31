import Foundation

/// What must be equal for a request to match a recorded one: method, URL and body.
///
/// Differences that mean nothing are removed first. Swift dictionaries have a new order in every
/// process, so query items, form fields and JSON keys are sorted. Multipart boundaries are random.
public struct RequestKey: Hashable, Sendable {
  let method: String
  let url: String
  let body: Data

  public init(_ request: RecordedRequest, rules: Rules) {
    method = request.method.uppercased()
    url = Self.normalize(url: request.url, rules: rules)
    body = Self.normalize(body: request.body, contentType: request.headers.first(named: "Content-Type"), rules: rules)
  }

  private static func normalize(url: String, rules: Rules) -> String {
    guard var components = URLComponents(string: url) else { return url }
    components.scheme = components.scheme?.lowercased()
    components.host = components.host?.lowercased()
    components.fragment = nil
    switch (components.scheme, components.port) {
    case ("http", 80), ("https", 443): components.port = nil
    default: break
    }
    if components.percentEncodedPath.isEmpty { components.percentEncodedPath = "/" }
    if let query = components.percentEncodedQuery {
      let sorted = sortedFields(query, ignoring: rules.ignoreQueryItems)
      components.percentEncodedQuery = sorted.isEmpty ? nil : sorted
    }
    return components.string ?? url
  }

  private static func normalize(body: Data, contentType: String?, rules: Rules) -> Data {
    guard !body.isEmpty, let contentType else { return body }
    let type = contentType.prefix { $0 != ";" }.trimmingCharacters(in: .whitespaces).lowercased()
    if type.hasSuffix("/json") || type.hasSuffix("+json") {
      return normalizeJSON(body, rules: rules) ?? body
    }
    if type == "application/x-www-form-urlencoded" {
      // URLSession also gives this type to bodies without one, so it can be anything.
      if let json = normalizeJSON(body, rules: rules) { return json }
      guard let form = String(data: body, encoding: .utf8) else { return body }
      return Data(sortedFields(form, ignoring: rules.ignoreBodyFields).utf8)
    }
    if type.hasPrefix("multipart/"), let boundary = boundary(in: contentType) {
      return replace(Data(boundary.utf8), in: body, with: Data("boundary".utf8))
    }
    return body
  }

  /// Sorts `name=value` pairs by name. Values of a repeated name keep their order.
  private static func sortedFields(_ string: String, ignoring ignored: Set<String>) -> String {
    let fields = string.split(separator: "&").map { field in
      let name = String(field.prefix { $0 != "=" })
      return (name: name.removingPercentEncoding ?? name, field: field)
    }
    return fields.enumerated()
      .filter { !ignored.contains($0.element.name) }
      .sorted { ($0.element.name, $0.offset) < ($1.element.name, $1.offset) }
      .map { String($0.element.field) }
      .joined(separator: "&")
  }

  /// Returns nil if the body is not a JSON object or array.
  private static func normalizeJSON(_ body: Data, rules: Rules) -> Data? {
    guard let value = try? JSONSerialization.jsonObject(with: body) else { return nil }
    return try? JSONSerialization.data(withJSONObject: strip(value, of: rules.ignoreBodyFields), options: .sortedKeys)
  }

  private static func strip(_ value: Any, of ignored: Set<String>) -> Any {
    if ignored.isEmpty { return value }
    if let object = value as? [String: Any] {
      return object.filter { !ignored.contains($0.key) }.mapValues { strip($0, of: ignored) }
    }
    if let array = value as? [Any] { return array.map { strip($0, of: ignored) } }
    return value
  }

  private static func boundary(in contentType: String) -> String? {
    for parameter in contentType.split(separator: ";").dropFirst() {
      let parts = parameter.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
      if parts.count == 2, parts[0].lowercased() == "boundary" {
        let value = parts[1].trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        return value.isEmpty ? nil : value
      }
    }
    return nil
  }

  private static func replace(_ needle: Data, in body: Data, with replacement: Data) -> Data {
    var result = Data()
    var start = body.startIndex
    while let range = body.range(of: needle, in: start ..< body.endIndex) {
      result += body[start ..< range.lowerBound] + replacement
      start = range.upperBound
    }
    return result + body[start...]
  }
}
