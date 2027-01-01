import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import NIOSSL
import SimVCRCore
import Synchronization

/// A complete request. `url` is absolute for proxied requests and a path otherwise.
public struct HTTPRequest: Sendable {
  public var method: String
  public var url: String
  public var headers: [Header]
  public var body: Data
}

/// An HTTP/1.1 server on 127.0.0.1. With `interceptTLS` set it is also a proxy: it accepts `CONNECT` and
/// answers the TLS connection itself, with the context returned for the host.
public final class HTTPServer: Sendable {
  public typealias RequestHandler = @Sendable (HTTPRequest, ResponseWriter) -> Void
  public typealias TLSContextProvider = @Sendable (_ host: String) throws -> NIOSSLContext

  struct Options: Sendable {
    var tls: NIOSSLContext?
    var interceptTLS: TLSContextProvider?
    var log: Log
    /// The client did not accept the certificate for an origin.
    var onRejected: @Sendable (_ origin: String) -> Void
    var onRequest: RequestHandler
  }

  private let options: Options
  private let listener = Mutex<(any Channel)?>(nil)
  private let connections = Mutex<[ObjectIdentifier: any Channel]>([:])

  public init(
    tls: NIOSSLContext? = nil,
    interceptTLS: TLSContextProvider? = nil,
    log: @escaping Log = { _ in },
    onRejected: @escaping @Sendable (_ origin: String) -> Void = { _ in },
    onRequest: @escaping RequestHandler
  ) {
    options = Options(
      tls: tls, interceptTLS: interceptTLS, log: log, onRejected: onRejected, onRequest: onRequest
    )
  }

  /// Starts listening and returns the port. Port 0 picks a free one.
  @discardableResult
  public func start(port: Int = 0) async throws -> Int {
    let channel = try await bootstrap().bind(host: "127.0.0.1", port: port).get()
    listener.withLock { $0 = channel }
    return channel.localAddress?.port ?? port
  }

  /// Starts listening on a socket that is already bound.
  public func start(socket: Int32) async throws {
    let channel = try await bootstrap().withBoundSocket(socket).get()
    listener.withLock { $0 = channel }
  }

  private func bootstrap() -> ServerBootstrap {
    ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
      .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
      .childChannelInitializer { [options, weak self] channel in
        self?.track(channel)
        return channel.eventLoop.makeCompletedFuture {
          if let tls = options.tls {
            try channel.pipeline.syncOperations.addHandler(NIOSSLServerHandler(context: tls))
          }
          try HTTPPipeline.add(to: channel, options: options, origin: nil)
        }
      }
  }

  public func closeConnections() {
    for channel in connections.withLock({ Array($0.values) }) {
      channel.close(promise: nil)
    }
  }

  public func stop() async {
    let channel = listener.withLock { listener in
      defer { listener = nil }
      return listener
    }
    try? await channel?.close()
    closeConnections()
  }

  private func track(_ channel: any Channel) {
    let id = ObjectIdentifier(channel)
    connections.withLock { $0[id] = channel }
    channel.closeFuture.whenComplete { [weak self] _ in
      self?.connections.withLock { $0[id] = nil }
    }
  }
}

public typealias Log = @Sendable (String) -> Void

/// Sends one response. Safe to use from any thread, in order.
public struct ResponseWriter: Sendable {
  let channel: any Channel
  let keepAlive: Bool
  let isHEAD: Bool

  /// Starts a response. Without a `Content-Length` the body is sent in chunks.
  public func head(status: Int, headers: [Header]) {
    var fields = HTTPHeaders(headers.map { ($0.name, $0.value) })
    if !keepAlive { fields.replaceOrAdd(name: "Connection", value: "close") }
    let head = HTTPResponseHead(version: .http1_1, status: .init(statusCode: status), headers: fields)
    channel.writeAndFlush(HTTPServerResponsePart.head(head), promise: nil)
  }

  /// Returns when the data is on its way.
  @discardableResult
  public func body(_ data: Data) -> EventLoopFuture<Void> {
    guard !isHEAD, !data.isEmpty else { return channel.eventLoop.makeSucceededVoidFuture() }
    return channel.writeAndFlush(HTTPServerResponsePart.body(.byteBuffer(ByteBuffer(bytes: data))))
  }

  public func end() {
    let done = channel.writeAndFlush(HTTPServerResponsePart.end(nil))
    if !keepAlive { done.whenComplete { [channel] _ in channel.close(promise: nil) } }
  }

  /// Breaks the connection, so the client sees a network error. `sent` is the last part it must still get.
  public func abort(after sent: EventLoopFuture<Void>? = nil) {
    guard let sent else { return channel.close(promise: nil) }
    sent.whenComplete { [channel] _ in channel.close(promise: nil) }
  }

  public func send(status: Int, headers: [Header] = [], body: Data = Data()) {
    var headers = headers
    // A HEAD response keeps the length of the body it stands for. 1xx, 204 and 304 have none.
    if !isHEAD {
      headers.removeAll { $0.name.lowercased() == "content-length" }
      if status >= 200, status != 204, status != 304 { headers.append(Header("Content-Length", "\(body.count)")) }
    }
    head(status: status, headers: headers)
    self.body(body)
    end()
  }

  public func send(status: Int, json: some Encodable) {
    let body = (try? JSONEncoder().encode(json)) ?? Data()
    send(status: status, headers: [Header("Content-Type", "application/json")], body: body)
  }
}

private extension String {
  func trimmingSuffix(_ suffix: String) -> String {
    hasSuffix(suffix) ? String(dropLast(suffix.count)) : self
  }
}

private enum HTTPPipeline {
  static func add(to channel: any Channel, options: HTTPServer.Options, origin: String?) throws {
    let encoder = HTTPResponseEncoder()
    let decoder = ByteToMessageHandler(HTTPRequestDecoder(leftOverBytesStrategy: .forwardBytes))
    let pipelining = HTTPServerPipelineHandler()
    let requests = RequestHandler(options: options, origin: origin)
    var handlers: [any ChannelHandler & RemovableChannelHandler] = [encoder, decoder]
    if let interceptTLS = options.interceptTLS, origin == nil {
      let connect = ConnectHandler(options: options, interceptTLS: interceptTLS)
      connect.replaced = [encoder, decoder, pipelining, requests]
      handlers.append(connect)
    }
    handlers += [pipelining, requests]
    try channel.pipeline.syncOperations.addHandlers(handlers)
  }
}

/// Answers `CONNECT host:port`, then replaces the HTTP handlers with TLS and a fresh set for that host.
private final class ConnectHandler: ChannelInboundHandler, RemovableChannelHandler {
  typealias InboundIn = HTTPServerRequestPart
  typealias InboundOut = HTTPServerRequestPart

  let options: HTTPServer.Options
  let interceptTLS: HTTPServer.TLSContextProvider
  var replaced: [any RemovableChannelHandler] = []
  private var authority: String?

  init(options: HTTPServer.Options, interceptTLS: @escaping HTTPServer.TLSContextProvider) {
    self.options = options
    self.interceptTLS = interceptTLS
  }

  func channelRead(context: ChannelHandlerContext, data: NIOAny) {
    switch unwrapInboundIn(data) {
    case let .head(head) where head.method == .CONNECT:
      authority = head.uri
    case .end where authority != nil:
      upgrade(context: context)
    default:
      if authority == nil { context.fireChannelRead(data) }
    }
  }

  private func upgrade(context: ChannelHandlerContext) {
    guard let authority, let target = URLComponents(string: "https://\(authority)"), let host = target.host else {
      return context.close(promise: nil)
    }
    let isPlain = target.port == 80
    // The default port is left out, as in the URL that the app used.
    let origin = isPlain ? "http://" + authority.trimmingSuffix(":80") : "https://" + authority.trimmingSuffix(":443")
    let channel = context.channel
    let operations = context.pipeline.syncOperations
    let removals = (replaced + [self]).map { operations.removeHandler($0) }
    let removed = EventLoopFuture.andAllSucceed(removals, on: context.eventLoop)
    removed.assumeIsolated().whenComplete { [options, interceptTLS] _ in
      do {
        channel.writeAndFlush(ByteBuffer(string: "HTTP/1.1 200 Connection Established\r\n\r\n"), promise: nil)
        if !isPlain {
          try channel.pipeline.syncOperations.addHandler(NIOSSLServerHandler(context: interceptTLS(host)))
        }
        try HTTPPipeline.add(to: channel, options: options, origin: origin)
      } catch {
        options.log("Cannot intercept \(authority): \(error)")
        channel.close(promise: nil)
      }
    }
  }
}

/// Collects a request and passes it on.
private final class RequestHandler: ChannelInboundHandler, RemovableChannelHandler {
  typealias InboundIn = HTTPServerRequestPart

  private let options: HTTPServer.Options
  private let origin: String?
  private var head: HTTPRequestHead?
  private var body = ByteBuffer()

  init(options: HTTPServer.Options, origin: String?) {
    self.options = options
    self.origin = origin
  }

  func channelRead(context: ChannelHandlerContext, data: NIOAny) {
    switch unwrapInboundIn(data) {
    case let .head(head):
      self.head = head
      body.clear()
    case var .body(part):
      body.writeBuffer(&part)
    case .end:
      guard let head else { return }
      self.head = nil
      let request = HTTPRequest(
        method: head.method.rawValue,
        url: (origin ?? "") + head.uri,
        headers: head.headers.map { Header($0.name, $0.value) },
        body: Data(body.readableBytesView)
      )
      let writer = ResponseWriter(channel: context.channel, keepAlive: head.isKeepAlive, isHEAD: head.method == .HEAD)
      options.onRequest(request, writer)
    }
  }

  func errorCaught(context: ChannelHandlerContext, error: any Error) {
    // Other errors, such as a connection closed without a goodbye, are normal.
    if let origin, case NIOSSLError.handshakeFailed? = error as? NIOSSLError { options.onRejected(origin) }
    context.close(promise: nil)
  }
}
