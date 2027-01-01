import Foundation
import SimVCRCore

/// Output for GitHub Actions, which sets `GITHUB_ACTIONS` to `true`.
enum GitHubActions {
  /// One annotation per host, so that a run with many tests stays readable.
  static func annotate(_ report: RunReport) {
    for host in report.hosts {
      let level = host.action == .failed ? "error" : host.action == .blocked ? "warning" : "notice"
      let requests = host.requests == 1 ? "1 request" : "\(host.requests) requests"
      let message = "\(host.name): \(requests) without a recording \(RunReport.verb(host.action)), in "
        + host.tests.joined(separator: ", ")
      print("::\(level) title=simvcr::\(escape(message))")
    }
  }

  static func append(_ markdown: String, to file: URL) throws {
    let handle = try FileHandle(forWritingTo: file)
    defer { try? handle.close() }
    try handle.seekToEnd()
    try handle.write(contentsOf: Data((markdown + "\n").utf8))
  }

  /// Workflow commands end at a line break.
  static func escape(_ text: String) -> String {
    text.replacingOccurrences(of: "%", with: "%25").replacingOccurrences(of: "\r", with: "%0D")
      .replacingOccurrences(of: "\n", with: "%0A")
  }
}
