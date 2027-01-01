import Foundation
import Synchronization

/// Calls back once when a process ends, or right away if it is already gone.
public final class ProcessWatch: Sendable {
  private let source: any DispatchSourceProcess
  private let onExit: Mutex<(@Sendable () -> Void)?>

  public init(pid: Int32, onExit: @escaping @Sendable () -> Void) {
    self.onExit = Mutex(onExit)
    source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .global())
    source.setEventHandler { [weak self] in self?.ended() }
    source.resume()
    if kill(pid, 0) != 0, errno == ESRCH { ended() }
  }

  deinit {
    source.cancel()
  }

  public func cancel() {
    onExit.withLock { $0 = nil }
    source.cancel()
  }

  private func ended() {
    let callback = onExit.withLock { onExit in
      defer { onExit = nil }
      return onExit
    }
    callback?()
  }
}
