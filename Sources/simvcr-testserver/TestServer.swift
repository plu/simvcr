import Foundation
import SimVCRCore
import SimVCRProxy
import Synchronization

/// Plays the internet for the integration tests: simvcr-testserver <port> <directory for its certificate> <host>
@main
enum TestServer {
  static func main() async throws {
    let arguments = CommandLine.arguments
    guard arguments.count == 4, let port = Int(arguments[1]) else {
      print("usage: simvcr-testserver <port> <certificate directory> <host>")
      exit(64)
    }
    let authority = try CertificateAuthority(directory: URL(filePath: arguments[2]))
    let counts = Counts()
    let server = try HTTPServer(tls: authority.serverContext(for: arguments[3])) { request, response in
      print("\(request.method) \(request.url)")
      fflush(stdout)
      respond(to: request, response, counts)
    }
    try await server.start(port: port)
    try await Task.sleep(for: .seconds(86400))
  }

  /// How often each path was requested, so that every response differs from the one before.
  final class Counts: Sendable {
    private let counts = Mutex<[String: Int]>([:])

    func next(_ path: String) -> Int {
      counts.withLock { $0[path, default: 0] += 1; return $0[path, default: 0] }
    }
  }

  private static func respond(to request: HTTPRequest, _ response: ResponseWriter, _ counts: Counts) {
    let count = counts.next(request.url)
    if request.url == "/echo" {
      response.send(status: 200, headers: [Header("Content-Type", "application/json")], body: request.body)
    } else if request.url == "/page" {
      let html = """
      <html><body><p id="text">loading</p><script>
      fetch("/page-data").then(r => r.text()).then(t => document.getElementById("text").innerText = "page got " + t)
      </script></body></html>
      """
      response.send(status: 200, headers: [Header("Content-Type", "text/html")], body: Data(html.utf8))
    } else {
      // Asks for caching on purpose: simvcr must still see every request.
      let headers = [Header("Content-Type", "text/plain"), Header("Cache-Control", "max-age=3600")]
      response.send(status: 200, headers: headers, body: Data("\(request.url) \(count)".utf8))
    }
  }
}
