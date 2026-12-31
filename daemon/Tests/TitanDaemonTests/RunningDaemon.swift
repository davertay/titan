import ClientProtocol
import Foundation
import Logging
import ServiceLifecycle
import Testing

@testable import TitanDaemon

let testToken = ClientToken(rawValue: "correct-token")!
let testHostToken = HostToken(rawValue: "host-token")!

/// Runs a daemon on a free port for the length of `body`, then shuts it down and waits for it to stop.
func withDaemon<Result: Sendable>(
  hostTokens: any HostTokenStoring = InMemoryHostTokenStore(),
  _ body: (Int) async throws -> Result
) async throws -> Result {
  let (ports, continuation) = AsyncStream<Int>.makeStream()
  let logger = Logger(label: "test") { _ in SwiftLogNoOpLogHandler() }
  let settings = ConnectionSettings(port: 0, token: testToken)
  let daemon = Daemon(settings: settings, hostTokens: hostTokens, logger: logger) { continuation.yield($0) }
  let group = ServiceGroup(services: [daemon], logger: logger)
  let running = Task {
    defer { continuation.finish() }
    try await group.run()
  }
  guard let port = await ports.first(where: { _ in true }) else {
    try await running.value
    throw CancellationError()
  }

  do {
    let result = try await body(port)
    await group.triggerGracefulShutdown()
    try await running.value
    return result
  } catch {
    await group.triggerGracefulShutdown()
    try await running.value
    throw error
  }
}

func request(path: String, port: Int, authorization: String?) -> URLRequest {
  var request = URLRequest(url: URL(string: "ws://127.0.0.1:\(port)\(path)")!)
  request.setValue(authorization, forHTTPHeaderField: "Authorization")
  return request
}

/// The HTTP status the daemon answers a WebSocket upgrade with. Closes the connection if it opened.
func upgradeStatus(path: String, port: Int, authorization: String?) async -> Int? {
  let task = URLSession.shared.webSocketTask(with: request(path: path, port: port, authorization: authorization))
  task.resume()
  defer { task.cancel(with: .normalClosure, reason: nil) }
  _ = try? await task.sendPing()
  return (task.response as? HTTPURLResponse)?.statusCode
}

extension URLSessionWebSocketTask {
  /// Waits for the pong, which shows that the connection is open and being served.
  func sendPing() async throws {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
      sendPing { error in
        if let error { continuation.resume(throwing: error) } else { continuation.resume() }
      }
    }
  }
}

/// Opens a WebSocket on a bare TCP connection, which never answers what the daemon sends. The caller closes it.
func silentWebSocket(path: String, port: Int, token: String) throws -> Int32 {
  let descriptor = try #require(tcpConnection(to: "127.0.0.1", port: port))
  let request = [
    "GET \(path) HTTP/1.1", "Host: 127.0.0.1", "Connection: Upgrade", "Upgrade: websocket",
    "Sec-WebSocket-Version: 13", "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==", "Authorization: Bearer \(token)", "", "",
  ]
  .joined(separator: "\r\n")
  #expect(send(descriptor, request, request.utf8.count, 0) == request.utf8.count)
  var response = [UInt8](repeating: 0, count: 1024)
  let count = recv(descriptor, &response, response.count, 0)
  #expect(String(decoding: response.prefix(max(count, 0)), as: UTF8.self).hasPrefix("HTTP/1.1 101"))
  return descriptor
}

/// Opens a TCP connection, or returns `nil` if it is refused or takes over a second. The caller closes it.
func tcpConnection(to address: String, port: Int) -> Int32? {
  var socketAddress = sockaddr_in()
  socketAddress.sin_family = sa_family_t(AF_INET)
  socketAddress.sin_port = in_port_t(port).bigEndian
  guard inet_pton(AF_INET, address, &socketAddress.sin_addr) == 1 else { return nil }
  let descriptor = socket(AF_INET, SOCK_STREAM, 0)
  var seconds: Int32 = 1
  setsockopt(descriptor, IPPROTO_TCP, TCP_CONNECTIONTIMEOUT, &seconds, socklen_t(MemoryLayout<Int32>.size))
  let result = withUnsafePointer(to: &socketAddress) {
    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
  }
  if result == 0 { return descriptor }
  close(descriptor)
  return nil
}

/// This machine's IPv4 addresses, except loopback ones.
func externalAddresses() -> [String] {
  var first: UnsafeMutablePointer<ifaddrs>?
  guard getifaddrs(&first) == 0 else { return [] }
  defer { freeifaddrs(first) }
  return sequence(first: first, next: { $0?.pointee.ifa_next })
    .compactMap { interface in
      guard let interface = interface?.pointee, let address = interface.ifa_addr, address.pointee.sa_family == sa_family_t(AF_INET) else { return nil }
      guard interface.ifa_flags & UInt32(IFF_LOOPBACK) == 0 else { return nil }
      var name = [CChar](repeating: 0, count: Int(NI_MAXHOST))
      guard getnameinfo(address, socklen_t(address.pointee.sa_len), &name, socklen_t(name.count), nil, 0, NI_NUMERICHOST) == 0 else { return nil }
      return String(decoding: name.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
    }
}
