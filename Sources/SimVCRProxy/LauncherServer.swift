import Foundation
import SimVCRCore

/// The launcher's API. UI tests ask it for their simvcr, and a simvcr in a terminal registers with it.
public final class LauncherServer: Sendable {
  /// The UI test helper knows it too.
  public static let defaultPort = 8973

  private struct ServerRequest: Decodable {
    var source: String
    var pid: Int32
  }

  private struct Registration: Decodable {
    var project: String
    var port: Int
    var pid: Int32
  }

  private struct Answer: Encodable {
    var `protocol` = SimVCRProtocol.version
    var port: Int
  }

  private let server: HTTPServer

  public init(directory: ServerDirectory) {
    server = HTTPServer { request, response in
      Task { await Self.handle(request, response, directory) }
    }
  }

  @discardableResult
  public func start(port: Int) async throws -> Int {
    try await server.start(port: port)
  }

  /// Serves on a socket that is already bound, such as launchd's.
  public func start(socket: Int32) async throws {
    try await server.start(socket: socket)
  }

  public func stop() async {
    await server.stop()
  }

  private static func handle(_ request: HTTPRequest, _ response: ResponseWriter, _ directory: ServerDirectory) async {
    func refuse(_ status: Int, _ error: String) {
      response.send(status: status, json: ["error": error])
    }
    if let refusal = LocalRequest.refusal(of: request) { return refuse(refusal.status, refusal.error) }
    let path = request.url.split(separator: "/")
    guard request.method == "POST", path == ["v1", "servers"] || path == ["v1", "registrations"] else {
      return refuse(404, SimVCRProtocol.helperIsTooOld)
    }
    do {
      let isTest = path[1] == "servers"
      let mismatch = try SimVCRProtocol.mismatch(
        in: request.body, ifOlder: isTest ? SimVCRProtocol.helperIsTooOld : "This simvcr is too old. Update it.",
        ifNewer: "The launcher is too old. Run: simvcr install"
      )
      if let mismatch { return refuse(409, mismatch) }
      if isTest {
        let ask = try JSONDecoder().decode(ServerRequest.self, from: request.body)
        guard ask.pid > 0 else { return refuse(400, "Not a process: \(ask.pid)") }
        let port = try await directory.port(source: ask.source, runner: ask.pid)
        response.send(status: 200, json: Answer(port: port))
      } else {
        let terminal = try JSONDecoder().decode(Registration.self, from: request.body)
        guard terminal.pid > 0 else { return refuse(400, "Not a process: \(terminal.pid)") }
        try await directory.register(project: terminal.project, port: terminal.port, pid: terminal.pid)
        response.send(status: 200, json: Answer(port: terminal.port))
      }
    } catch let error as DecodingError {
      refuse(400, "Cannot read the request: \(error)")
    } catch let error as ServerDirectory.Conflict {
      refuse(409, error.description)
    } catch {
      refuse(500, "\(error)")
    }
  }
}
