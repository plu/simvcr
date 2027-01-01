import Foundation
import SimVCRCore
import SimVCRProxy

/// Talks to the launcher.
struct LauncherClient {
  struct NotRunning: Error, CustomStringConvertible {
    let description = "The launcher is not running. Run: simvcr install"
  }

  private struct Registration: Encodable {
    var `protocol` = SimVCRProtocol.version
    var project: String
    var port: Int
    var pid = getpid()
  }

  let port: Int

  /// Sends the tests inside a folder to this process, which listens on `port`.
  func register(project: URL, port: Int) async throws {
    let body = try JSONEncoder().encode(Registration(project: project.path, port: port))
    let (status, data) = try await post("registrations", body)
    guard status == 200 else {
      let message = try? JSONDecoder().decode([String: String].self, from: data)["error"]
      throw SimVCRError(message ?? "The launcher answered with status \(status)")
    }
  }

  /// Whether it is the launcher that answers, and not another program on its port.
  func isRunning() async -> Bool {
    await (try? post("servers", Data("{}".utf8)).status) == 409
  }

  private func post(_ path: String, _ body: Data) async throws -> (status: Int, data: Data) {
    guard let url = URL(string: "http://127.0.0.1:\(port)/v1/\(path)") else { throw NotRunning() }
    // launchd can wait for 10 seconds before it starts a program again.
    var request = URLRequest(url: url, timeoutInterval: 20)
    request.httpMethod = "POST"
    request.httpBody = body
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    let configuration = URLSessionConfiguration.ephemeral
    configuration.connectionProxyDictionary = [:]
    let session = URLSession(configuration: configuration)
    defer { session.finishTasksAndInvalidate() }
    do {
      let (data, response) = try await session.data(for: request)
      return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
    } catch let error as URLError where error.code == .cannotConnectToHost {
      throw NotRunning()
    }
  }
}
