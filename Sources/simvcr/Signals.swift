import Foundation
import Synchronization

/// Catches Ctrl-C and `kill`, so the simulators get their direct connection back before simvcr ends.
final class Signals: Sendable {
  private struct State {
    var received = false
    var process: Process?
    var waiter: CheckedContinuation<Void, Never>?
  }

  private let state = Mutex(State())
  private let sources: [any DispatchSourceSignal]

  init() {
    sources = [SIGINT, SIGTERM, SIGHUP].map { number in
      signal(number, SIG_IGN)
      return DispatchSource.makeSignalSource(signal: number, queue: .global())
    }
    for source in sources {
      source.setEventHandler { [weak self] in self?.receive() }
      source.resume()
    }
  }

  /// Returns when a signal arrives.
  func wait() async -> Int32 {
    await withCheckedContinuation { continuation in
      let isDone = state.withLock { state in
        if !state.received { state.waiter = continuation }
        return state.received
      }
      if isDone { continuation.resume() }
    }
    return 0
  }

  /// Ends `wait` as Ctrl-C does, once this process's input closes.
  func followInput() {
    DispatchQueue.global().async { [weak self] in
      _ = try? FileHandle.standardInput.readToEnd()
      self?.receive()
    }
  }

  func forward(to process: Process) {
    state.withLock { $0.process = process }
  }

  private func receive() {
    let waiter = state.withLock { state in
      state.received = true
      if let process = state.process, process.isRunning { process.interrupt() }
      defer { state.waiter = nil }
      return state.waiter
    }
    waiter?.resume()
  }
}
