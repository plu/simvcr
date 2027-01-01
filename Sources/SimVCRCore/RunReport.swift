import Foundation

/// What happened in a whole run of simvcr, for the summary at its end.
public struct RunReport: Equatable, Sendable {
  /// What simvcr did with a request that had no recorded response.
  public enum Action: String, Sendable {
    /// Answered as if the app were offline. The test goes on.
    case blocked
    /// Answered with status 599, and the test failed.
    case failed
    /// Passed on to the real server, and added to the recording if the test passes.
    case recorded
  }

  public struct Miss: Equatable, Sendable {
    public var test: String
    public var request: Unmatched
    public var action: Action

    public init(test: String, request: Unmatched, action: Action) {
      self.test = test
      self.request = request
      self.action = action
    }

    public var host: String {
      URLComponents(string: request.url)?.host ?? request.url
    }

    /// Method and URL without query and fragment, which often differ in every request.
    var endpoint: String {
      guard var components = URLComponents(string: request.url) else { return "\(request.method) \(request.url)" }
      components.query = nil
      components.fragment = nil
      return "\(request.method) \(components.string ?? request.url)"
    }
  }

  /// The requests of one host that had no recording, all handled the same way.
  public struct Host: Equatable, Sendable {
    public var name: String
    public var action: Action
    public var requests: Int
    public var tests: [String]
    /// Most requested first.
    public var endpoints: [Endpoint]
  }

  /// A method and a URL without query, with how often it was requested.
  public struct Endpoint: Equatable, Sendable {
    public var name: String
    public var requests: Int
  }

  public let mode: String
  public private(set) var tests: [String] = []
  public private(set) var saved: [String] = []
  public private(set) var misses: [Miss] = []
  /// Requests to hosts that are not in `includeHosts`, by host.
  public private(set) var excluded: [String: Int] = [:]

  /// `mode` is `record` or `replay`, as in the command.
  public init(mode: String) {
    self.mode = mode
  }

  public mutating func finished(
    _ test: String, misses: [Unmatched] = [], action: Action, excluded: [String: Int] = [:]
  ) {
    tests.append(test)
    self.misses += misses.map { Miss(test: test, request: $0, action: action) }
    self.excluded.merge(excluded, uniquingKeysWith: +)
  }

  /// Hosts that are not in `includeHosts`, most requests first, such as `a.com (14), b.com (3)`.
  private var excludedList: String? {
    guard !excluded.isEmpty else { return nil }
    return excluded.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
      .map { "\($0.key) (\($0.value))" }.joined(separator: ", ")
  }

  public mutating func saved(_ test: String) {
    saved.append(test)
  }

  /// Most requests first.
  public var hosts: [Host] {
    let groups = Dictionary(grouping: misses) { HostKey(name: $0.host, action: $0.action) }
    return groups.map { key, misses in
      var counts: [String: Int] = [:]
      for miss in misses {
        counts[miss.endpoint, default: 0] += 1
      }
      let endpoints = counts.map { Endpoint(name: $0.key, requests: $0.value) }
        .sorted { $0.requests != $1.requests ? $0.requests > $1.requests : $0.name < $1.name }
      return Host(
        name: key.name, action: key.action, requests: misses.count, tests: Set(misses.map(\.test)).sorted(),
        endpoints: endpoints
      )
    }
    .sorted { lhs, rhs in
      lhs.requests != rhs.requests
        ? lhs.requests > rhs.requests : (lhs.name, lhs.action.rawValue) < (rhs.name, rhs.action.rawValue)
    }
  }

  private struct HostKey: Hashable {
    var name: String
    var action: Action
  }

  // MARK: - Text

  /// Lines for the terminal, or none if every request had a recording.
  public var lines: [String] {
    var lines: [String] = []
    let hosts = hosts
    if !hosts.isEmpty {
      let affected = Set(misses.map(\.test)).count
      let requests = plural(misses.count, "request")
      lines.append("\(requests) in \(affected) of \(plural(tests.count, "test")) had no recording:")
      lines += hosts.map { host in
        let requests = plural(host.requests, "request")
        return "  \(host.name): \(requests) \(Self.verb(host.action)) in \(plural(host.tests.count, "test"))"
      }
    }
    if let excludedList { lines.append("Not in includeHosts, so not recorded: \(excludedList)") }
    return lines
  }

  // MARK: - Markdown

  /// For the summary of a GitHub Actions job.
  public func markdown(maxEndpoints: Int = 20) -> String {
    var text = "### simvcr \(mode)\n\n"
    if mode == "record" {
      text += "Saved \(plural(saved.count, "recording")) of \(plural(tests.count, "test")).\n"
    }
    let hosts = hosts
    let excluded = excludedList.map { "\nNot in `includeHosts`, so not recorded: \($0)\n" } ?? ""
    guard !hosts.isEmpty else {
      if mode == "replay" { text += "Every request of \(plural(tests.count, "test")) had a recording.\n" }
      return text + excluded
    }
    let affected = Set(misses.map(\.test)).count
    text += "\(plural(misses.count, "request")) in \(affected) of \(plural(tests.count, "test")) had no recording.\n\n"
    text += "| Host | Requests | Tests | What simvcr did |\n|---|---:|---:|---|\n"
    for host in hosts {
      text += "| \(code(host.name)) | \(host.requests) | \(host.tests.count) | \(Self.verb(host.action)) |\n"
    }
    for host in hosts {
      // Markdown does not work inside HTML.
      text += "\n<details><summary><code>\(html(host.name))</code> (\(Self.verb(host.action)))</summary>\n\n"
      for endpoint in host.endpoints.prefix(maxEndpoints) {
        text += "- \(code(endpoint.name))\(endpoint.requests > 1 ? " ×\(endpoint.requests)" : "")\n"
      }
      if host.endpoints.count > maxEndpoints {
        text += "- and \(plural(host.endpoints.count - maxEndpoints, "other endpoint"))\n"
      }
      text += "\nTests: \(host.tests.map(code).joined(separator: ", "))\n\n</details>\n"
    }
    return text + excluded
  }

  public static func verb(_ action: Action) -> String {
    switch action {
    case .blocked: "blocked"
    case .failed: "failed the test"
    case .recorded: "recorded"
    }
  }

  private func html(_ text: String) -> String {
    text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
      .replacingOccurrences(of: ">", with: "&gt;")
  }

  private func code(_ text: String) -> String {
    "`\(text.replacingOccurrences(of: "`", with: "%60"))`"
  }
}

func plural(_ number: Int, _ noun: String) -> String {
  "\(number) \(noun)\(number == 1 ? "" : "s")"
}
