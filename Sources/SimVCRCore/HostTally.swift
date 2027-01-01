import Synchronization

/// Counts requests by host, from any thread.
public final class HostTally: Sendable {
  private let counts = Mutex<[String: Int]>([:])

  public init() {}

  public func add(_ host: String) {
    counts.withLock { $0[host.lowercased(), default: 0] += 1 }
  }

  public var all: [String: Int] {
    counts.withLock { $0 }
  }
}
