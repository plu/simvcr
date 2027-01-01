import Foundation
import SimVCRCore

/// What the UI test helper, the launcher and simvcr say to each other.
public enum SimVCRProtocol {
  /// Changes only when the requests do, not with each release. The helper has its own copy, `HelperProtocol`.
  public static let version = 1

  static let helperIsTooOld = "The UI test helper is too old for this simvcr. Update the SimVCRTesting package."

  struct Versioned: Decodable {
    var `protocol`: Int?
  }

  /// Why a request cannot be understood, or nil if it can.
  static func mismatch(in body: Data, ifOlder: String = helperIsTooOld, ifNewer: String) throws -> String? {
    let other = try JSONDecoder().decode(Versioned.self, from: body).protocol ?? 0
    if other < version { return ifOlder }
    if other > version { return ifNewer }
    return nil
  }
}

enum LocalRequest {
  /// Keeps out web pages that are open on this Mac.
  static func refusal(of request: HTTPRequest) -> (status: Int, error: String)? {
    // A page cannot send this type here without asking first, and simvcr never agrees.
    guard request.headers.first(named: "Content-Type") == "application/json" else {
      return (415, "Send application/json")
    }
    // A page whose own host name points to this Mac does not need to ask.
    guard request.headers.first(named: "Host")?.split(separator: ":").first == "127.0.0.1" else {
      return (403, "Use 127.0.0.1")
    }
    return nil
  }
}
