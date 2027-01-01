import Foundation

/// The traffic of one test as text. The UI test helper attaches it to the test, where Xcode keeps it if the test
/// fails. It has no headers, because they often hold credentials, and bodies only of requests, shortened.
public struct TrafficLog: Equatable, Sendable {
  public struct Entry: Equatable, Sendable {
    var request: String
    var answer: String?
    var body: String?
    var isMiss = false

    /// A request that got a recorded answer, or one that is being recorded.
    init(_ interaction: Interaction) {
      request = "\(interaction.request.method) \(interaction.request.url)"
      answer = interaction.outcome.summary
    }

    /// A request without a recording. Its body shows how it differs from the recorded ones.
    init(miss reason: String, _ request: RecordedRequest) {
      self.init(unused: request)
      answer = reason
      isMiss = true
    }

    /// A recorded request that the app did not make.
    init(unused request: RecordedRequest) {
      self.request = "\(request.method) \(request.url)"
      body = TrafficLog.describe(request.body)
    }

    private func text(mark: String) -> String {
      var lines = ["\(mark)\(request)" + (answer.map { " → \($0)" } ?? "")]
      if let body {
        lines += "sent: \(body)".split(whereSeparator: \.isNewline).map { "       \($0)" }
      }
      return lines.joined(separator: "\n")
    }

    func numbered(_ number: Int) -> String {
      let digits = "\(number)"
      let padding = String(repeating: " ", count: max(0, 3 - digits.count))
      return text(mark: "\(isMiss ? "!" : " ")\(padding)\(digits) ")
    }

    var unnumbered: String {
      text(mark: "     ")
    }
  }

  static let bodyLimit = 1000

  private var sections: [String]

  public init(recording: Recording, excluded: [String: Int] = [:]) {
    sections = ["\(recording.test), recorded by simvcr"]
    addRequests(recording.interactions.map(Entry.init))
    addExcluded(excluded)
  }

  /// `added` are the requests without a recording that the real server answered.
  public init(
    replaying test: String, player: Player, action: RunReport.Action, added: [Interaction] = [],
    excluded: [String: Int] = [:]
  ) {
    sections = ["\(test), replayed by simvcr"]
    let entries = player.log
    let misses = entries.count(where: \.isMiss)
    if misses > 0 {
      let what = switch action {
      case .blocked: "blocked, as if the app were offline"
      case .failed: "answered with status 599"
      case .recorded: "passed on to the real server"
      }
      sections.append("Requests without a recording, marked with \"!\": \(misses). They were \(what).")
    }
    addRequests(entries)
    add("Answered by the real server:", added.map { Entry($0).unnumbered })
    // The requests of one endpoint are next to each other, so their bodies are easy to compare.
    let unused = player.unused.map { Entry(unused: $0.request) }.sorted { $0.request < $1.request }
    add("Recorded, but not requested:", unused.map(\.unnumbered))
    addExcluded(excluded)
  }

  public var text: String {
    sections.joined(separator: "\n\n") + "\n"
  }

  private mutating func addRequests(_ entries: [Entry]) {
    if entries.isEmpty { return sections.append("The app made no requests.") }
    add("Requests:", entries.enumerated().map { $1.numbered($0 + 1) })
  }

  private mutating func addExcluded(_ hosts: [String: Int]) {
    add("Not in includeHosts:", hosts.sorted { $0.key < $1.key }.map { "     \($0.key) (\($0.value))" })
  }

  private mutating func add(_ title: String, _ lines: [String]) {
    if !lines.isEmpty { sections.append(([title] + lines).joined(separator: "\n")) }
  }

  /// Nil if there is no body.
  static func describe(_ body: Data) -> String? {
    if body.isEmpty { return nil }
    guard let text = String(data: body, encoding: .utf8) else { return "\(body.count) bytes that are not text" }
    let start = text.prefix(bodyLimit)
    return start.endIndex == text.endIndex ? text : "\(start)… (\(body.count) bytes in total)"
  }
}

private extension Interaction.Outcome {
  var summary: String {
    switch self {
    case let .response(response):
      switch response.ending {
      case .complete: "\(response.status)"
      case .broken: "\(response.status), then the connection broke"
      case .open: "\(response.status), still open when the test ended"
      }
    case let .failure(reason): "failed: \(reason)"
    case .pending: "no answer before the test ended"
    }
  }
}
