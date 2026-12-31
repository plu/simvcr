import AsyncHTTPClient
import Foundation
import SimVCRCore

public enum Mode: String, Codable, Sendable {
  case record, replay
}

/// What simvcr changes in a simulator.
public protocol SimulatorControlling: Sendable {
  func trust(certificate: URL, udid: String) async throws
  /// Sends the simulator's traffic to the proxy until `clearProxy`.
  func setProxy(port: Int, udid: String) async throws
  /// Whether something else replaced the proxy since the last `setProxy`, even if only for a moment.
  func proxyWasLost(udid: String) async -> Bool
  func clearProxy(udid: String) async throws
}

public enum TestResult: String, Codable, Sendable {
  case passed, failed, skipped
}

public struct FinishResult: Codable, Equatable, Sendable {
  public var unmatched: [Unmatched]
}

/// Starts and ends tests. Each simulator has its own proxy and at most one test at a time.
public actor SessionManager {
  private enum Traffic {
    case recording(RecordingSession)
    case replaying(ReplaySession)
  }

  private struct Session {
    let id: String
    let udid: String
    let test: String
    let traffic: Traffic
  }

  private struct Simulator {
    let proxy: ProxyServer
    let port: Int
  }

  public struct NoRecording: Error, Equatable {
    public let test: String
  }

  public nonisolated let mode: Mode
  private let store: RecordingStore
  private let rules: Rules
  private let authority: CertificateAuthority
  private let client: HTTPClient
  private let control: any SimulatorControlling
  private let log: Log
  private var simulators: [String: Task<Simulator, any Error>] = [:]
  private var sessions: [String: Session] = [:]
  /// Ended tests that wait for their result.
  private var pending: [String: Recording] = [:]
  /// Passed tests whose recordings could not be written.
  public private(set) var unsaved: [String] = []

  public init(
    mode: Mode, store: RecordingStore, authority: CertificateAuthority, client: HTTPClient,
    control: any SimulatorControlling, log: @escaping Log = { _ in }
  ) throws {
    self.mode = mode
    self.store = store
    self.authority = authority
    self.client = client
    self.control = control
    self.log = log
    rules = try Rules.load(from: store.directory)
  }

  /// Returns the session's ID once the simulator's traffic goes to it.
  public func start(test: String, udid: String) async throws -> String {
    guard let udid = UUID(uuidString: udid)?.uuidString else { throw SimVCRError("Not a simulator ID: \"\(udid)\"") }
    _ = try store.file(for: test)
    for old in sessions.values.filter({ $0.udid == udid }) {
      log("\(old.test) never ended; discarding it")
      sessions[old.id] = nil
    }
    let traffic: Traffic
    switch mode {
    case .record:
      traffic = .recording(RecordingSession(client: client, rules: rules, log: log))
    case .replay:
      guard let recording = try store.load(test) else { throw NoRecording(test: test) }
      traffic = .replaying(ReplaySession(recording: recording, rules: rules, log: log))
    }
    let simulator = try await simulator(udid)
    // Every time: a simulator that was restarted has lost the setting, and this starts the watch for losses.
    try await control.setProxy(port: simulator.port, udid: udid)
    let session = Session(id: UUID().uuidString, udid: udid, test: test, traffic: traffic)
    switch traffic {
    case let .recording(recording): simulator.proxy.setSession(recording)
    case let .replaying(replaying): simulator.proxy.setSession(replaying)
    }
    sessions[session.id] = session
    log("\(mode == .record ? "Recording" : "Replaying") \(test)")
    return session.id
  }

  /// Ends a session, or returns nil if there is no such session. A recording is not saved yet: `tearDown` comes
  /// later and can still fail the test, see `report`.
  public func finish(id: String) async throws -> FinishResult? {
    guard let session = sessions.removeValue(forKey: id) else { return nil }
    let wasLost = await control.proxyWasLost(udid: session.udid)
    var unmatched: [Unmatched] = []
    switch session.traffic {
    case let .recording(recording):
      let interactions = await recording.finish()
      if !wasLost { pending[id] = Recording(test: session.test, interactions: interactions) }
    case let .replaying(replaying):
      for interaction in replaying.player.unused {
        log("Not used by \(session.test): \(interaction.request.method) \(interaction.request.url)")
      }
      unmatched = replaying.player.unmatched
    }
    // A new test may have started on this simulator while the last requests completed.
    if !sessions.values.contains(where: { $0.udid == session.udid }) {
      try? await simulators[session.udid]?.value.proxy.setSession(nil)
    }
    if wasLost {
      log("The proxy setting was replaced during \(session.test)")
      throw SimVCRError(
        "The Mac's network settings changed during this test, so requests may have bypassed simvcr. Run it again."
      )
    }
    return FinishResult(unmatched: unmatched)
  }

  /// Saves the recording of an ended session if its test passed. Returns false if there is no such recording.
  public func report(_ result: TestResult, id: String) throws -> Bool {
    guard let recording = pending.removeValue(forKey: id) else { return false }
    let test = recording.test
    // A skipped test needs a recording too, or it could not start during replay.
    guard try result == .passed || (result == .skipped && store.load(test) == nil) else {
      log("\(test) \(result == .failed ? "failed" : "was skipped"); its recording was not saved")
      return true
    }
    do {
      try store.save(recording)
    } catch {
      unsaved.append(test)
      log("Cannot save \(test): \(error)")
      throw error
    }
    log("Saved \(test): requests: \(recording.interactions.count)")
    return true
  }

  /// Gives every simulator its direct connection back.
  public func shutdown() async {
    for (udid, simulator) in simulators {
      guard let simulator = try? await simulator.value else { continue }
      // Fails for test clones that are already gone, which is fine.
      try? await control.clearProxy(udid: udid)
      await simulator.proxy.stop()
    }
    simulators = [:]
    try? await client.shutdown()
  }

  private func simulator(_ udid: String) async throws -> Simulator {
    if let simulator = simulators[udid] { return try await simulator.value }
    let task = Task { [control, authority, rules, log] in
      try await control.trust(certificate: authority.certificateFile, udid: udid)
      let proxy = ProxyServer(authority: authority, rules: rules, log: log)
      return try await Simulator(proxy: proxy, port: proxy.start())
    }
    simulators[udid] = task
    do {
      return try await task.value
    } catch {
      simulators[udid] = nil
      throw error
    }
  }
}
