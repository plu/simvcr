import Foundation
import SimVCRCore

/// Answers from a recording. Never uses the network.
public final class ReplaySession: TrafficSession {
  /// Not a registered status, so it cannot be mistaken for a recorded one.
  public static let missStatus = 599

  public let player: Player
  private let rules: Rules
  private let log: Log

  public init(recording: Recording, rules: Rules, log: @escaping Log = { _ in }) {
    player = Player(recording: recording, rules: rules)
    self.rules = rules
    self.log = log
  }

  public func handle(_ request: RecordedRequest, host: String, response: ResponseWriter) {
    if rules.ignores(host: host) { return response.abort() }
    switch player.next(for: request) {
    case let .play(interaction):
      switch interaction.outcome {
      case let .response(recorded):
        response.send(status: recorded.status, headers: recorded.headers, body: recorded.body)
      case .failure:
        response.abort()
      }
    case let .miss(unmatched):
      log("No response for \(unmatched.method) \(unmatched.url): \(unmatched.reason)")
      response.send(status: Self.missStatus, json: unmatched)
    }
  }
}
