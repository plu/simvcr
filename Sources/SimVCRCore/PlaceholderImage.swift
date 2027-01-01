import Foundation

/// Stands in for images whose content was not saved, see `Rules.placeholderImages`.
public enum PlaceholderImage {
  /// A transparent PNG of one pixel.
  public static let png = Data(
    base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII="
  ) ?? Data()

  /// Complete, successful responses with a bitmap. SVG is text that apps parse, so it is kept.
  public static func applies(to response: RecordedResponse) -> Bool {
    guard response.ending == .complete, (200 ..< 300).contains(response.status),
          let type = response.headers.first(named: "Content-Type")?.lowercased() else { return false }
    return type.hasPrefix("image/") && !type.hasPrefix("image/svg")
  }

  /// The response without its content, as it is saved.
  public static func strip(_ response: RecordedResponse) -> RecordedResponse {
    var response = response
    response.body = Data()
    response.placeholder = true
    return response
  }

  /// The headers replay sends with the placeholder.
  public static func headers(replacing recorded: [Header]) -> [Header] {
    let replaced: Set = ["content-type", "content-encoding", "etag", "last-modified", "digest"]
    return recorded.filter { !replaced.contains($0.name.lowercased()) } + [Header("Content-Type", "image/png")]
  }
}
