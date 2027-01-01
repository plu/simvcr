import Foundation
import SimVCRCore

/// The API the UI tests use to say when a test starts and ends.
public struct ControlServer: Sendable {
  private struct StartRequest: Decodable {
    var pid: Int32
    var udid: String
    var test: String
    /// The folder with the recordings.
    var directory: String
  }

  private struct StartResponse: Encodable {
    var `protocol` = SimVCRProtocol.version
    var id: String
    var mode: Mode
  }

  private struct ResultRequest: Decodable {
    var result: TestResult
  }

  private let server: HTTPServer

  public init(manager: SessionManager) {
    server = HTTPServer { request, response in
      Task { await Self.handle(request, response, manager) }
    }
  }

  @discardableResult
  public func start(port: Int = 0) async throws -> Int {
    try await server.start(port: port)
  }

  public func stop() async {
    await server.stop()
  }

  private static func start(
    _ request: HTTPRequest, _ response: ResponseWriter, _ manager: SessionManager
  ) async throws {
    let simVCRIsTooOld = "This simvcr is too old for the UI test helper. Update simvcr."
    if let mismatch = try SimVCRProtocol.mismatch(in: request.body, ifNewer: simVCRIsTooOld) {
      return response.send(status: 409, json: ["error": mismatch])
    }
    let start = try JSONDecoder().decode(StartRequest.self, from: request.body)
    guard start.pid > 0 else {
      return response.send(status: 400, json: ["error": "Not a process: \(start.pid)"])
    }
    guard start.directory.hasPrefix("/") else {
      return response.send(status: 400, json: ["error": "Not an absolute path: \(start.directory)"])
    }
    let directory = URL(filePath: start.directory, directoryHint: .isDirectory)
    let id = try await manager.start(test: start.test, directory: directory, udid: start.udid, pid: start.pid)
    // The helper reports the result only for `record`, and that is what a recording that may change needs.
    let mode: Mode = manager.savesRecordings ? .record : .replay
    response.send(status: 201, json: StartResponse(id: id, mode: mode))
  }

  private static func handle(_ request: HTTPRequest, _ response: ResponseWriter, _ manager: SessionManager) async {
    if let refusal = LocalRequest.refusal(of: request) {
      return response.send(status: refusal.status, json: ["error": refusal.error])
    }
    let path = request.url.split(separator: "/")
    do {
      if request.method == "POST", path == ["v1", "sessions"] {
        try await start(request, response, manager)
      } else if request.method == "POST", path.count == 4, path[..<2] == ["v1", "sessions"], path[3] == "finish" {
        guard let result = try await manager.finish(id: String(path[2])) else {
          return response.send(status: 404, json: ["error": "No such session"])
        }
        response.send(status: 200, json: result)
      } else if request.method == "POST", path.count == 4, path[..<2] == ["v1", "sessions"], path[3] == "result" {
        let result = try JSONDecoder().decode(ResultRequest.self, from: request.body).result
        guard try await manager.report(result, id: String(path[2])) else {
          return response.send(status: 404, json: ["error": "No such recording"])
        }
        response.send(status: 200, json: [String: String]())
      } else {
        response.send(status: 404, json: ["error": "Not found"])
      }
    } catch let error as SessionManager.NoRecording {
      response.send(status: 404, json: ["error": error.description])
    } catch let error as DecodingError {
      response.send(status: 400, json: ["error": "Cannot read the request: \(error)"])
    } catch {
      response.send(status: 500, json: ["error": "\(error)"])
    }
  }
}
