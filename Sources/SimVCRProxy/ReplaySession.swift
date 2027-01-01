import Foundation
import SimVCRCore

/// Answers from a recording. Uses the network only for requests without one, and only if it is told to.
public final class ReplaySession: TrafficSession {
  /// What happens to a request that has no recorded response.
  public enum MissHandling: Sendable {
    /// Status 599, and the test fails.
    case fail
    /// The connection is closed, as if the app were offline. The test goes on.
    case block
    /// Passed on to the real server through this session, which records it.
    case forward(RecordingSession)

    public var action: RunReport.Action {
      switch self {
      case .fail: .failed
      case .block: .blocked
      case .forward: .recorded
      }
    }
  }

  /// Not a registered status, so it cannot be mistaken for a recorded one.
  public static let missStatus = 599

  public let recording: Recording
  public let player: Player
  public let misses: MissHandling
  /// Requests to hosts that are not in `includeHosts`. They are blocked, like those to ignored hosts.
  public let excluded = HostTally()
  private let rules: Rules
  private let log: Log

  public init(recording: Recording, rules: Rules, misses: MissHandling = .fail, log: @escaping Log = { _ in }) {
    self.recording = recording
    player = Player(recording: recording, rules: rules)
    self.misses = misses
    self.rules = rules
    self.log = log
  }

  public func handle(_ request: RecordedRequest, host: String, response: ResponseWriter) {
    switch rules.handling(of: host) {
    case .record: break
    case .ignore: return response.abort()
    case .exclude: excluded.add(host); return response.abort()
    }
    switch player.next(for: request) {
    case let .play(interaction): play(interaction.outcome, response: response)
    case let .miss(unmatched): handleMiss(unmatched, request, host: host, response: response)
    }
  }

  private func play(_ outcome: Interaction.Outcome, response: ResponseWriter) {
    switch outcome {
    case let .response(recorded) where recorded.placeholder == true:
      response.send(
        status: recorded.status, headers: PlaceholderImage.headers(replacing: recorded.headers),
        body: PlaceholderImage.png
      )
    case let .response(recorded) where recorded.ending == .complete:
      response.send(status: recorded.status, headers: recorded.headers, body: recorded.body)
    case let .response(recorded):
      response.head(status: recorded.status, headers: recorded.headers)
      let sent = response.body(recorded.body)
      if recorded.ending == .broken { response.abort(after: sent) }
    case .failure:
      response.abort()
    case .pending:
      break // No answer, as while recording. The connection is closed when the test ends.
    }
  }

  private func handleMiss(
    _ unmatched: Unmatched, _ request: RecordedRequest, host: String, response: ResponseWriter
  ) {
    let description = "\(unmatched.method) \(unmatched.url): \(unmatched.reason)"
    switch misses {
    case .fail:
      log("No response for \(description)")
      response.send(status: Self.missStatus, json: unmatched)
    case .block:
      log("Blocked \(description)")
      response.abort()
    case let .forward(recorder):
      log("Recording \(description)")
      recorder.handle(request, host: host, response: response)
    }
  }

  /// Ends the test. Returns the recording with the requests that were passed on added, or nil if there are none.
  public func finish() async -> Recording? {
    guard case let .forward(recorder) = misses else { return nil }
    let added = await recorder.finish()
    guard !added.isEmpty else { return nil }
    // Replay looks for each request in order among the recordings of the same request, so appending keeps what
    // was recorded first in front.
    return Recording(test: recording.test, interactions: recording.interactions + added)
  }
}
