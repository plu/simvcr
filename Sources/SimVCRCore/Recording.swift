import Foundation

/// Everything one test sent and received, in the order the requests were made.
public struct Recording: Codable, Equatable, Sendable {
  public static let currentVersion = 1

  public var version = Recording.currentVersion
  public var test: String
  public var recordedAt: Date
  public var interactions: [Interaction]

  public init(test: String, recordedAt: Date = Date(), interactions: [Interaction]) {
    self.test = test
    self.recordedAt = recordedAt
    self.interactions = interactions
  }
}

public struct Interaction: Codable, Equatable, Sendable {
  public var request: RecordedRequest
  public var outcome: Outcome

  public init(request: RecordedRequest, outcome: Outcome) {
    self.request = request
    self.outcome = outcome
  }

  public enum Outcome: Codable, Equatable, Sendable {
    case response(RecordedResponse)
    /// The server could not be reached, or the connection broke before a response.
    case failure(String)
    /// The server had not answered when the test ended, as with long polling.
    case pending
  }
}

public struct RecordedRequest: Codable, Equatable, Sendable {
  public var method: String
  public var url: String
  public var headers: [Header]
  public var body: Data

  public init(method: String, url: String, headers: [Header] = [], body: Data = Data()) {
    self.method = method
    self.url = url
    self.headers = headers
    self.body = body
  }
}

public struct RecordedResponse: Codable, Equatable, Sendable {
  public enum Ending: String, Codable, Sendable {
    case complete
    /// The connection broke in the middle of the body.
    case broken
    /// The body was still arriving when the test ended, as with an event stream.
    case open
  }

  public var status: Int
  public var headers: [Header]
  public var body: Data
  public var ending: Ending
  /// True if the image was not saved, and replay sends `PlaceholderImage.png`. Left out of the file otherwise.
  public var placeholder: Bool?

  public init(
    status: Int, headers: [Header] = [], body: Data = Data(), ending: Ending = .complete, placeholder: Bool? = nil
  ) {
    self.status = status
    self.headers = headers
    self.body = body
    self.ending = ending
    self.placeholder = placeholder
  }
}

/// A header field. An array of these keeps order and duplicates, which `Set-Cookie` needs.
public struct Header: Codable, Equatable, Sendable {
  public var name: String
  public var value: String

  public init(_ name: String, _ value: String) {
    self.name = name
    self.value = value
  }
}

public extension [Header] {
  func first(named name: String) -> String? {
    first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
  }
}
