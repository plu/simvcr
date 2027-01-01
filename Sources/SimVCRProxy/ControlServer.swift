import Foundation
import SimVCRCore

/// The API the UI tests use to say when a test starts and ends.
public struct ControlServer: Sendable {
  public static let defaultPort = 8973

  private struct StartRequest: Decodable {
    var udid: String
    var test: String
  }

  private struct StartResponse: Encodable {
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
  public func start(port: Int = defaultPort) async throws -> Int {
    try await server.start(port: port)
  }

  public func stop() async {
    await server.stop()
  }

  private static func handle(_ request: HTTPRequest, _ response: ResponseWriter, _ manager: SessionManager) async {
    // A web page open on this Mac cannot send this type here without asking first, and simvcr never agrees.
    guard request.headers.first(named: "Content-Type") == "application/json" else {
      return response.send(status: 415, json: ["error": "Send application/json"])
    }
    let path = request.url.split(separator: "/")
    do {
      if request.method == "POST", path == ["v1", "sessions"] {
        let start = try JSONDecoder().decode(StartRequest.self, from: request.body)
        let id = try await manager.start(test: start.test, udid: start.udid)
        // The helper reports the result only for `record`, and that is what a recording that may change needs.
        let mode: Mode = manager.savesRecordings ? .record : .replay
        response.send(status: 201, json: StartResponse(id: id, mode: mode))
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
      response.send(status: 404, json: ["error": "No recording for \(error.test)"])
    } catch let error as DecodingError {
      response.send(status: 400, json: ["error": "Cannot read the request: \(error)"])
    } catch {
      response.send(status: 500, json: ["error": "\(error)"])
    }
  }
}
