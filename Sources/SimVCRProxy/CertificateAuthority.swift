import CryptoKit
import Foundation
import NIOSSL
import SimVCRCore
import Synchronization
import X509

/// Signs a certificate for every host the simulator connects to. Only simulators trust it, never the Mac.
public final class CertificateAuthority: Sendable {
  public let certificateFile: URL
  private let certificate: Certificate
  private let key: P256.Signing.PrivateKey
  private let leafKey = P256.Signing.PrivateKey()
  private let contexts = Mutex<[String: NIOSSLContext]>([:])

  /// Reads the authority saved in `directory`, or creates it on first use.
  public init(directory: URL) throws {
    let certificateFile = directory.appending(path: "ca.pem")
    let keyFile = directory.appending(path: "ca.key")
    self.certificateFile = certificateFile
    // Two simvcr that start at once must not save the key of one and the certificate of the other.
    (certificate, key) = try withFileLock(directory.appending(path: "ca.lock")) {
      if let saved = Self.read(certificateFile, keyFile) { return saved }
      return try Self.create(certificateFile, keyFile)
    }
  }

  private static func read(_ certificateFile: URL, _ keyFile: URL) -> (Certificate, P256.Signing.PrivateKey)? {
    guard let pem = try? String(contentsOf: certificateFile, encoding: .utf8),
          let keyPEM = try? String(contentsOf: keyFile, encoding: .utf8),
          let certificate = try? Certificate(pemEncoded: pem),
          let key = try? P256.Signing.PrivateKey(pemRepresentation: keyPEM),
          certificate.notValidAfter > Date(timeIntervalSinceNow: 86400)
    else { return nil }
    return (certificate, key)
  }

  private static func create(
    _ certificateFile: URL, _ keyFile: URL
  ) throws -> (Certificate, P256.Signing.PrivateKey) {
    let key = P256.Signing.PrivateKey()
    let name = try DistinguishedName { CommonName("simvcr (\(ProcessInfo.processInfo.hostName.prefix(40)))") }
    let certificate = try Certificate(
      version: .v3,
      serialNumber: .init(),
      publicKey: .init(key.publicKey),
      notValidBefore: Date(timeIntervalSinceNow: -86400),
      notValidAfter: Date(timeIntervalSinceNow: 10 * 365 * 86400),
      issuer: name,
      subject: name,
      signatureAlgorithm: .ecdsaWithSHA256,
      extensions: Certificate.Extensions {
        Critical(BasicConstraints.isCertificateAuthority(maxPathLength: 0))
        Critical(KeyUsage(keyCertSign: true, cRLSign: true))
      },
      issuerPrivateKey: .init(key)
    )
    try? FileManager.default.removeItem(at: keyFile)
    let created = FileManager.default.createFile(
      atPath: keyFile.path, contents: Data(key.pemRepresentation.utf8), attributes: [.posixPermissions: 0o600]
    )
    guard created else { throw SimVCRError("Cannot write \(keyFile.path)") }
    try Data(certificate.serializeAsPEM().pemString.utf8).write(to: certificateFile, options: .atomic)
    return (certificate, key)
  }

  var publicKey: Data {
    key.publicKey.rawRepresentation
  }

  /// `~/Library/Application Support/simvcr`
  public static var defaultDirectory: URL {
    URL.applicationSupportDirectory.appending(path: "simvcr")
  }

  /// The TLS setup for a server that claims to be `host`.
  public func serverContext(for host: String) throws -> NIOSSLContext {
    let host = host.lowercased()
    if let context = contexts.withLock({ $0[host] }) { return context }
    let context = try makeContext(for: host)
    contexts.withLock { $0[host] = context }
    return context
  }

  private func makeContext(for host: String) throws -> NIOSSLContext {
    let leaf = try Certificate(
      version: .v3,
      serialNumber: .init(),
      publicKey: .init(leafKey.publicKey),
      notValidBefore: Date(timeIntervalSinceNow: -86400),
      notValidAfter: Date(timeIntervalSinceNow: 365 * 86400),
      issuer: certificate.subject,
      subject: DistinguishedName { CommonName("simvcr") },
      signatureAlgorithm: .ecdsaWithSHA256,
      extensions: Certificate.Extensions {
        Critical(BasicConstraints.notCertificateAuthority)
        try ExtendedKeyUsage([.serverAuth])
        SubjectAlternativeNames([Self.name(for: host)])
      },
      issuerPrivateKey: .init(key)
    )
    var configuration = try TLSConfiguration.makeServerConfiguration(
      certificateChain: [leaf, certificate].map {
        try .certificate(NIOSSLCertificate(bytes: Array($0.serializeAsPEM().pemString.utf8), format: .pem))
      },
      privateKey: .privateKey(NIOSSLPrivateKey(bytes: Array(leafKey.pemRepresentation.utf8), format: .pem))
    )
    configuration.applicationProtocols = ["http/1.1"]
    return try NIOSSLContext(configuration: configuration)
  }

  private static func name(for host: String) -> GeneralName {
    var v4 = in_addr()
    if inet_pton(AF_INET, host, &v4) == 1 {
      return .ipAddress(.init(contentBytes: withUnsafeBytes(of: v4) { ArraySlice($0) }))
    }
    var v6 = in6_addr()
    let bare = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
    if inet_pton(AF_INET6, bare, &v6) == 1 {
      return .ipAddress(.init(contentBytes: withUnsafeBytes(of: v6) { ArraySlice($0) }))
    }
    return .dnsName(host)
  }
}
