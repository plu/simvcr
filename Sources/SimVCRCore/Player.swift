import Foundation
import Synchronization

/// A request that replay had no response for.
public struct Unmatched: Codable, Equatable, Sendable {
  public var method: String
  public var url: String
  public var reason: String

  public init(method: String, url: String, reason: String) {
    self.method = method
    self.url = url
    self.reason = reason
  }
}

public enum Playback: Equatable, Sendable {
  case play(Interaction)
  case miss(Unmatched)
}

/// Hands out recorded interactions. Each is used once, in recorded order.
public final class Player: Sendable {
  private struct State {
    var remaining: [RequestKey: ArraySlice<Interaction>]
    var unmatched: [Unmatched] = []
  }

  private let rules: Rules
  private let recordedCounts: [RequestKey: Int]
  private let state: Mutex<State>

  public init(recording: Recording, rules: Rules) {
    let byKey = Dictionary(grouping: recording.interactions) { RequestKey($0.request, rules: rules) }
    self.rules = rules
    recordedCounts = byKey.mapValues(\.count)
    state = Mutex(State(remaining: byKey.mapValues { $0[...] }))
  }

  public func next(for request: RecordedRequest) -> Playback {
    let key = RequestKey(request, rules: rules)
    return state.withLock { state in
      if let interaction = state.remaining[key]?.popFirst() { return .play(interaction) }
      let reason = switch recordedCounts[key] {
      case nil: "never recorded"
      case 1: "the only recording is already used"
      case let count?: "all \(count) recordings are already used"
      }
      let miss = Unmatched(method: request.method, url: request.url, reason: reason)
      state.unmatched.append(miss)
      return .miss(miss)
    }
  }

  public var unmatched: [Unmatched] {
    state.withLock { $0.unmatched }
  }

  public var unused: [Interaction] {
    state.withLock { $0.remaining.values.flatMap(\.self) }
  }
}
