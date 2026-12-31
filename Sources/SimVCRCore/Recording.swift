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
  public var status: Int
  public var headers: [Header]
  public var body: Data

  public init(status: Int, headers: [Header] = [], body: Data = Data()) {
    self.status = status
    self.headers = headers
    self.body = body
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
