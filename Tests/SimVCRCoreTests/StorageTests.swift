import Foundation
import ImageIO
@testable import SimVCRCore
import Testing

final class StorageTests {
  let directory = FileManager.default.temporaryDirectory.appending(path: "simvcr-\(UUID().uuidString)")
  var store: RecordingStore {
    RecordingStore(directory: directory)
  }

  init() throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  }

  deinit {
    try? FileManager.default.removeItem(at: directory)
  }

  private func recording(body: Data = Data([0, 255, 10])) -> Recording {
    Recording(test: "LoginTests/testLogin", recordedAt: Date(timeIntervalSince1970: 1000), interactions: [
      Interaction(
        request: RecordedRequest(method: "POST", url: "https://a.com/", headers: [Header("A", "b")], body: body),
        outcome: .response(RecordedResponse(status: 200, headers: [Header("X", "1"), Header("X", "2")], body: body))
      ),
      Interaction(request: RecordedRequest(method: "GET", url: "https://b.com/"), outcome: .failure("offline")),
    ])
  }

  @Test func `a recording survives a round trip as one gzip file`() throws {
    let large = recording(body: Data((0 ..< 3_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31) }))
    try store.save(recording())
    try store.save(large)
    #expect(try store.load("LoginTests/testLogin") == large)
    let files = try FileManager.default.contentsOfDirectory(atPath: directory.appending(path: "LoginTests").path)
    #expect(files == ["testLogin.json.gz"])
    let magic = try Data(contentsOf: store.file(for: "LoginTests/testLogin")).prefix(2)
    #expect(magic == Data([0x1F, 0x8B]))
  }

  @Test func `a missing recording is nil`() throws {
    #expect(try store.load("LoginTests/testNothing") == nil)
  }

  @Test(arguments: ["../secret", "A/../../b", "/etc/passwd", "A//b", "", ".hidden", "A/b\0"])
  func `names that leave the folder are rejected`(name: String) {
    #expect(throws: SimVCRError.self) { try self.store.file(for: name) }
  }

  @Test func `a truncated recording names the file`() throws {
    try store.save(recording())
    let file = try store.file(for: "LoginTests/testLogin")
    try Data(contentsOf: file).dropLast(20).write(to: file)
    let error = #expect(throws: SimVCRError.self) { try self.store.load("LoginTests/testLogin") }
    #expect(error?.description.contains("testLogin.json.gz") == true)
  }

  @Test func `rules have defaults and report mistakes`() throws {
    #expect(try Rules.load(from: directory) == Rules())
    let file = directory.appending(path: "simvcr.json")
    try Data(#"{"ignoreQueryItems": ["ts"], "redactHeaders": ["X-Token"]}"#.utf8).write(to: file)
    let rules = try Rules.load(from: directory)
    #expect(rules == Rules(ignoreQueryItems: ["ts"], redactHeaders: ["x-token"]))
    for broken in [#"{"ignoreQuery": []}"#, "{", #"{"ignoreHosts": 1}"#] {
      try Data(broken.utf8).write(to: file)
      let error = #expect(throws: SimVCRError.self) { try Rules.load(from: self.directory) }
      #expect(error?.description.contains("simvcr.json") == true)
    }
  }

  @Test func `host patterns cover subdomains only`() {
    let rules = Rules(ignoreHosts: ["*.apple.com", "exact.com"])
    #expect(rules.ignores(host: "init.itunes.Apple.com"))
    #expect(rules.ignores(host: "exact.com"))
    #expect(!rules.ignores(host: "pineapple.com"))
    #expect(!rules.ignores(host: "sub.exact.com"))
    #expect(Rules().ignores(host: "token.safebrowsing.apple"))
    #expect(!Rules().ignores(host: "maps.googleapis.com"))
  }

  @Test func `only included hosts are recorded, and ignored hosts win`() throws {
    let file = directory.appending(path: "simvcr.json")
    let json = #"{"includeHosts": ["*.shop.test", "api.test"], "ignoreHosts": ["ads.shop.test"]}"#
    try Data(json.utf8).write(to: file)
    let rules = try Rules.load(from: directory)
    #expect(rules.handling(of: "www.shop.test") == .record)
    #expect(rules.handling(of: "API.test") == .record)
    #expect(rules.handling(of: "ads.shop.test") == .ignore)
    #expect(rules.handling(of: "sdk.example") == .exclude)
    #expect(Rules().handling(of: "sdk.example") == .record)
    #expect(Rules(includeHosts: ["*"], ignoreHosts: []).handling(of: "init.itunes.apple.com") == .record)
  }

  @Test func `the placeholder is an image that can be decoded`() throws {
    let source = try #require(CGImageSourceCreateWithData(PlaceholderImage.png as CFData, nil))
    let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    #expect(image.width == 256)
    #expect(image.height == 256)
  }

  @Test func `placeholders replace bitmaps of the listed hosts only`() {
    let rules = Rules(placeholderImages: ["img.test"])
    #expect(rules.usesPlaceholderImages(host: "IMG.test"))
    #expect(!rules.usesPlaceholderImages(host: "api.test"))
    #expect(Rules(placeholderImages: ["*"]).usesPlaceholderImages(host: "api.test"))
    func response(_ type: String, status: Int = 200, ending: RecordedResponse.Ending = .complete) -> RecordedResponse {
      RecordedResponse(status: status, headers: [Header("Content-Type", type)], body: Data("x".utf8), ending: ending)
    }
    #expect(PlaceholderImage.applies(to: response("image/jpeg")))
    #expect(PlaceholderImage.applies(to: response("IMAGE/webp")))
    #expect(!PlaceholderImage.applies(to: response("image/svg+xml")))
    #expect(!PlaceholderImage.applies(to: response("application/json")))
    #expect(!PlaceholderImage.applies(to: response("image/jpeg", status: 404)))
    #expect(!PlaceholderImage.applies(to: response("image/jpeg", ending: .broken)))
    #expect(PlaceholderImage.strip(response("image/jpeg")).body.isEmpty)
  }

  @Test func `credentials are redacted`() {
    let redactor = Redactor(rules: Rules(redactHeaders: ["X-Token"]))
    let headers = [
      Header("authorization", "Bearer abc"), Header("Cookie", "a=b"), Header("x-token", "abc"),
      Header("Set-Cookie", "session=abc=; Path=/; HttpOnly"), Header("Accept", "*/*"),
    ]
    #expect(redactor.redact(headers).map(\.value) == [
      "REDACTED", "REDACTED", "REDACTED", "session=REDACTED; Path=/; HttpOnly", "*/*",
    ])
  }
}
