import Foundation
@testable import SimVCRCore
import Testing

private func key(
  _ url: String = "https://example.com/", method: String = "GET", type: String? = nil, body: String = "",
  rules: Rules = Rules()
) -> RequestKey {
  let headers = type.map { [Header("content-type", $0)] } ?? []
  return RequestKey(RecordedRequest(method: method, url: url, headers: headers, body: Data(body.utf8)), rules: rules)
}

struct RequestKeyTests {
  @Test func `method, path, query and body all count`() {
    #expect(key() != key(method: "POST"))
    #expect(key("https://example.com/a") != key("https://example.com/b"))
    #expect(key("https://example.com/?a=1") != key("https://example.com/?a=2"))
    #expect(key(method: "POST", body: "a") != key(method: "POST", body: "b"))
    #expect(key("http://example.com/") != key("https://example.com/"))
  }

  @Test func `equivalent URLs match`() {
    #expect(key("https://EXAMPLE.com:443") == key("https://example.com/"))
    #expect(key("https://example.com:8443/") != key("https://example.com/"))
  }

  @Test func `query order does not matter, but the order of repeated items does`() {
    #expect(key("https://example.com/?a=1&b=2") == key("https://example.com/?b=2&a=1"))
    #expect(key("https://example.com/?a=1&a=2") != key("https://example.com/?a=2&a=1"))
  }

  @Test func `JSON and forms match by value`() {
    let json = "application/json; charset=utf-8"
    #expect(key(type: json, body: #"{"a":1,"b":[1,2]}"#) == key(type: json, body: #"{ "b": [1, 2], "a": 1 }"#))
    #expect(key(type: json, body: #"{"b":[1,2]}"#) != key(type: json, body: #"{"b":[2,1]}"#))
    let form = "application/x-www-form-urlencoded"
    #expect(key(type: form, body: "a=1&b=2") == key(type: form, body: "b=2&a=1"))
  }

  @Test func `bodies of an unknown type are compared by what they are`() {
    // URLSession calls every body without a type a form.
    let form = "application/x-www-form-urlencoded"
    #expect(key(type: form, body: #"{"a":1,"b":2}"#) == key(type: form, body: #"{"b":2,"a":1}"#))
    func binary(_ bytes: [UInt8]) -> RequestKey {
      let headers = [Header("Content-Type", form)]
      return RequestKey(
        RecordedRequest(method: "POST", url: "https://a.com/", headers: headers, body: Data(bytes)), rules: Rules()
      )
    }
    #expect(binary([0xFF, 1]) != binary([0xFE, 1]))
    for type in ["", ";", " ; charset=utf-8"] {
      #expect(key(type: type, body: "a") == key(type: type, body: "a"))
      #expect(key(type: type, body: "a") != key(type: type, body: "b"))
    }
  }

  @Test func `a random multipart boundary does not matter`() {
    func multipart(_ boundary: String, _ content: String) -> RequestKey {
      let type = "multipart/form-data; boundary=\"\(boundary)\""
      return key(type: type, body: "--\(boundary)\r\n\r\n\(content)\r\n--\(boundary)--")
    }
    #expect(multipart("one", "x") == multipart("another", "x"))
    #expect(multipart("one", "x") != multipart("one", "y"))
  }

  @Test func `ignored fields do not matter`() {
    let rules = Rules(ignoreQueryItems: ["ts"], ignoreBodyFields: ["id"])
    #expect(key("https://example.com/?ts=1", rules: rules) == key("https://example.com/", rules: rules))
    let json = "application/json"
    #expect(key(type: json, body: #"{"x":[{"id":1,"n":2}]}"#, rules: rules)
      == key(type: json, body: #"{"x":[{"id":9,"n":2}]}"#, rules: rules))
  }
}

struct PlayerTests {
  private func interaction(_ url: String, _ status: Int) -> Interaction {
    Interaction(request: RecordedRequest(method: "GET", url: url), outcome: .response(RecordedResponse(status: status)))
  }

  @Test func `repeated requests get their responses in recorded order`() {
    let interactions = [
      interaction("https://a.com/", 201), interaction("https://b.com/", 202), interaction("https://a.com/", 203),
    ]
    let player = Player(recording: Recording(test: "T/t", interactions: interactions), rules: Rules())
    let request = RecordedRequest(method: "GET", url: "https://a.com/")
    #expect(player.next(for: request) == .play(interactions[0]))
    #expect(player.next(for: request) == .play(interactions[2]))
    #expect(player.unused == [interactions[1]])
    let miss = Unmatched(method: "GET", url: "https://a.com/", reason: "all 2 recordings are already used")
    #expect(player.next(for: request) == .miss(miss))
    #expect(player.unmatched == [miss])
  }

  @Test func `an unknown request is a miss`() {
    let player = Player(recording: Recording(test: "T/t", interactions: []), rules: Rules())
    let miss = Unmatched(method: "GET", url: "https://a.com/", reason: "never recorded")
    #expect(player.next(for: RecordedRequest(method: "GET", url: "https://a.com/")) == .miss(miss))
  }

  @Test func `concurrent requests never share a response`() async {
    let recording = Recording(test: "T/t", interactions: (0 ..< 1000).map { interaction("https://a.com/", $0) })
    let player = Player(recording: recording, rules: Rules())
    let statuses = await withTaskGroup(of: Int?.self) { group in
      for _ in 0 ..< 1000 {
        group.addTask {
          guard case let .play(interaction) = player.next(for: RecordedRequest(method: "GET", url: "https://a.com/")),
                case let .response(response) = interaction.outcome else { return nil }
          return response.status
        }
      }
      return await group.reduce(into: Set<Int>()) { if let status = $1 { $0.insert(status) } }
    }
    #expect(statuses.count == 1000)
    #expect(player.unused.isEmpty)
  }
}
