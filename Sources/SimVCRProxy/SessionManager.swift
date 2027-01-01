import AsyncHTTPClient
import Foundation
import SimVCRCore

public enum Mode: String, Codable, Sendable {
  case record, replay
}

/// What replay does with a request that has no recorded response.
public enum ReplayPolicy: Sendable {
  /// Close the connection, as if the app were offline, and report it at the end. The test goes on.
  case lenient
  /// Answer with status 599 and fail the test.
  case strict
  /// Pass it on to the real server, and add it to the recording if the test passes.
  case recordMissing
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
  /// A `TrafficLog`, for the helper to attach to the test.
  public var traffic: String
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
  public nonisolated let policy: ReplayPolicy
  private let store: RecordingStore
  private let rules: Rules
  private let authority: CertificateAuthority
  private let client: HTTPClient
  private let control: any SimulatorControlling
  private let log: Log
  private var simulators: [String: Task<Simulator, any Error>] = [:]
  private var sessions: [String: Session] = [:]
  /// Ended tests that wait for their result, with what to save if they pass. Nil if there is nothing new.
  private var pending: [String: Recording?] = [:]
  /// Passed tests whose recordings could not be written.
  public private(set) var unsaved: [String] = []
  public private(set) var runReport: RunReport

  /// `policy` only matters for replay.
  public init(
    mode: Mode, policy: ReplayPolicy = .lenient, store: RecordingStore, authority: CertificateAuthority,
    client: HTTPClient, control: any SimulatorControlling, log: @escaping Log = { _ in }
  ) throws {
    self.mode = mode
    self.policy = policy
    runReport = RunReport(mode: mode.rawValue)
    self.store = store
    self.authority = authority
    self.client = client
    self.control = control
    self.log = log
    rules = try Rules.load(from: store.directory)
  }

  /// Whether the UI test helper must report test results, because a passed test can change its recording.
  public nonisolated var savesRecordings: Bool {
    mode == .record || policy == .recordMissing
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
      let misses: ReplaySession.MissHandling = switch policy {
      case .lenient: .block
      case .strict: .fail
      case .recordMissing: .forward(RecordingSession(client: client, rules: rules, log: log))
      }
      traffic = .replaying(ReplaySession(recording: recording, rules: rules, misses: misses, log: log))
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
    let traffic: TrafficLog
    switch session.traffic {
    case let .recording(recording):
      let recorded = await Recording(test: session.test, interactions: recording.finish())
      if !wasLost { pending[id] = .some(recorded) }
      traffic = TrafficLog(recording: recorded, excluded: recording.excluded.all)
      runReport.finished(session.test, action: .recorded, excluded: recording.excluded.all)
    case let .replaying(replaying):
      for interaction in replaying.player.unused {
        log("Not used by \(session.test): \(interaction.request.method) \(interaction.request.url)")
      }
      let misses = replaying.player.unmatched
      if case .fail = replaying.misses { unmatched = misses }
      runReport.finished(
        session.test, misses: misses, action: replaying.misses.action, excluded: replaying.excluded.all
      )
      let updated = await replaying.finish()
      // The helper reports the result of every test, so each needs an entry, even without anything to save.
      if policy == .recordMissing, !wasLost { pending[id] = .some(updated) }
      let added = updated?.interactions.dropFirst(replaying.recording.interactions.count) ?? []
      traffic = TrafficLog(
        replaying: session.test, player: replaying.player, action: replaying.misses.action, added: Array(added),
        excluded: replaying.excluded.all
      )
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
    return FinishResult(unmatched: unmatched, traffic: traffic.text)
  }

  /// Saves the recording of an ended session if its test passed and there is something to save. Returns false if
  /// there is no such session.
  public func report(_ result: TestResult, id: String) throws -> Bool {
    guard let entry = pending.removeValue(forKey: id) else { return false }
    guard let recording = entry else { return true }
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
    runReport.saved(test)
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
