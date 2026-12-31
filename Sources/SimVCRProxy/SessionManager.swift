import AsyncHTTPClient
import Foundation
import SimVCRCore

public enum Mode: String, Codable, Sendable {
  case record, replay
}

/// What simvcr changes in a simulator.
public protocol SimulatorControlling: Sendable {
  func trust(certificate: URL, udid: String) async throws
  func setProxy(port: Int, udid: String) async throws
  func clearProxy(udid: String) async throws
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
    // Every time: a simulator that was restarted has lost the setting.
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

  /// Ends a session, or returns nil if there is no such session.
  public func finish(id: String, passed: Bool) async throws -> FinishResult? {
    guard let session = sessions.removeValue(forKey: id) else { return nil }
    let result: Result<FinishResult, any Error>
    switch session.traffic {
    case let .recording(recording):
      let interactions = await recording.finish()
      result = Result { try save(interactions, of: session.test, passed: passed) }
    case let .replaying(replaying):
      for interaction in replaying.player.unused {
        log("Not used by \(session.test): \(interaction.request.method) \(interaction.request.url)")
      }
      result = .success(FinishResult(unmatched: replaying.player.unmatched))
    }
    // A new test may have started on this simulator while the last requests completed.
    if !sessions.values.contains(where: { $0.udid == session.udid }) {
      try? await simulators[session.udid]?.value.proxy.setSession(nil)
    }
    return try result.get()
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

  private func save(_ interactions: [Interaction], of test: String, passed: Bool) throws -> FinishResult {
    if passed {
      try store.save(Recording(test: test, interactions: interactions))
      log("Saved \(test): requests: \(interactions.count)")
    } else {
      log("\(test) failed; its recording was not saved")
    }
    return FinishResult(unmatched: [])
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
