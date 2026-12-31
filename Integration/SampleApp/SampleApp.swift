import SwiftUI
import WebKit

/// An ordinary app. It knows nothing about simvcr.
@main
struct SampleApp: App {
  var body: some Scene {
    WindowGroup { ContentView() }
  }
}

struct ContentView: View {
  private static let server = "https://api.simvcr.test:8975"
  @State private var results: [String] = []
  @State private var showsWeb = false

  var body: some View {
    VStack(spacing: 12) {
      Button("Count") { load { try await get("/count") } }
      Button("Single") { load { try await get("/single") } }
      Button("Unknown") { load { try await get("/unknown") } }
      Button("Post") { load { try await post() } }
      Button("Background") { load { try await BackgroundDownload.run(url("/background")) } }
      Button("Web") { showsWeb = true }
      Text(results.joined(separator: ", ")).accessibilityIdentifier("results")
      if showsWeb { WebView(url: url("/page")) }
    }
  }

  private func url(_ path: String) -> URL {
    URL(string: Self.server + path)!
  }

  private func load(_ request: @escaping () async throws -> String) {
    Task {
      do { try await results.append(request()) } catch { results.append("error \((error as NSError).code)") }
    }
  }

  private func get(_ path: String) async throws -> String {
    let (data, response) = try await URLSession.shared.data(from: url(path))
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    return status == 200 ? String(decoding: data, as: UTF8.self) : "status \(status)"
  }

  /// Several at once, so they can arrive in any order. Each must get its own response.
  private func post() async throws -> String {
    try await withThrowingTaskGroup(of: Bool.self) { group in
      for index in 0 ..< 10 {
        group.addTask {
          var request = await URLRequest(url: url("/echo"))
          request.httpMethod = "POST"
          request.setValue("application/json", forHTTPHeaderField: "Content-Type")
          // A dictionary: its order differs in every process.
          let object = ["index": "\(index)", "a": "1", "b": "2", "c": "3"]
          request.httpBody = try JSONSerialization.data(withJSONObject: object)
          let (data, _) = try await URLSession.shared.data(for: request)
          return try JSONSerialization.jsonObject(with: data) as? [String: String] == object
        }
      }
      var correct = 0
      for try await isCorrect in group where isCorrect {
        correct += 1
      }
      return "\(correct) correct"
    }
  }
}

struct WebView: UIViewRepresentable {
  let url: URL

  func makeUIView(context _: Context) -> WKWebView {
    let view = WKWebView()
    view.load(URLRequest(url: url))
    return view
  }

  func updateUIView(_: WKWebView, context _: Context) {}
}

/// Runs in the system's download process, not in the app.
final class BackgroundDownload: NSObject, URLSessionDownloadDelegate {
  private let continuation: CheckedContinuation<String, any Error>

  private init(_ continuation: CheckedContinuation<String, any Error>) {
    self.continuation = continuation
  }

  static func run(_ url: URL) async throws -> String {
    try await withCheckedThrowingContinuation { continuation in
      let configuration = URLSessionConfiguration.background(withIdentifier: UUID().uuidString)
      configuration.isDiscretionary = false
      let delegate = BackgroundDownload(continuation)
      URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil).downloadTask(with: url).resume()
    }
  }

  func urlSession(_: URLSession, downloadTask _: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
    continuation.resume(with: Result { try String(contentsOf: location, encoding: .utf8) })
  }

  func urlSession(_: URLSession, task _: URLSessionTask, didCompleteWithError error: (any Error)?) {
    if let error { continuation.resume(throwing: error) }
  }
}
