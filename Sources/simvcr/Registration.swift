import Foundation
import SimVCRProxy

/// Keeps the tests of a project coming to this simvcr. The launcher forgets it when it is restarted, so this registers
/// again every few seconds.
struct Registration {
  private let task: Task<Void, Never>

  /// Throws if the launcher is missing or refuses.
  init(project: URL, port: Int, log: @escaping Log) async throws {
    let client = LauncherClient(port: LaunchAgent().port)
    try await client.register(project: project, port: port)
    task = Task {
      var problem: String?
      while !Task.isCancelled {
        try? await Task.sleep(for: .seconds(5))
        if Task.isCancelled { return }
        do {
          try await client.register(project: project, port: port)
          if problem != nil { log("The launcher is back") }
          problem = nil
        } catch {
          if problem != "\(error)", !Task.isCancelled { log("Tests from Xcode may not reach this simvcr: \(error)") }
          problem = "\(error)"
        }
      }
    }
  }

  func cancel() {
    task.cancel()
  }
}
