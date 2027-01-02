import Foundation
import Testing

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
func silentWebSocket(path: String, port: Int, token: String) async throws -> Int32 {
  let descriptor = try #require(tcpConnection(to: "127.0.0.1", port: port))
  let request = [
    "GET \(path) HTTP/1.1", "Host: 127.0.0.1", "Connection: Upgrade", "Upgrade: websocket",
    "Sec-WebSocket-Version: 13", "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==", "Authorization: Bearer \(token)", "", "",
  ]
  .joined(separator: "\r\n")
  #expect(send(descriptor, request, request.utf8.count, 0) == request.utf8.count)
  do {
    let response = try await receive(from: descriptor, maxBytes: 1024)
    #expect(String(decoding: response, as: UTF8.self).hasPrefix("HTTP/1.1 101"))
    return descriptor
  } catch {
    close(descriptor)
    throw error
  }
}

/// Reads the next chunk from a socket without blocking a cooperative thread.
func receive(from descriptor: Int32, maxBytes: Int = 1 << 16) async throws -> [UInt8] {
  var polled = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
  var buffer = [UInt8](repeating: 0, count: maxBytes)
  while true {
    let ready = poll(&polled, 1, 0)
    if ready > 0 {
      let count = recv(descriptor, &buffer, buffer.count, MSG_DONTWAIT)
      if count >= 0 { return Array(buffer.prefix(count)) }
      if errno != EAGAIN, errno != EWOULDBLOCK, errno != EINTR {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
      }
    } else if ready < 0, errno != EINTR {
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
    try await Task.sleep(for: .milliseconds(5))
  }
}

/// Sends a short message on a socket from `silentWebSocket`.
func sendMessage(_ text: String, on descriptor: Int32) {
  let length = UInt16(text.utf8.count)
  // Clients must mask what they send. A mask of zeros leaves it readable.
  let header: [UInt8] = [0x81, 0x80 | 126, UInt8(length >> 8), UInt8(length & 0xFF), 0, 0, 0, 0]
  let frame = header + Array(text.utf8)
  #expect(send(descriptor, frame, frame.count, 0) == frame.count)
}

/// Picks a port below the range the system assigns from, so that a test running in parallel can't be given it.
func freePort() throws -> Int {
  for _ in 0..<100 {
    let port = Int.random(in: 20_000..<49_152)
    let descriptor = socket(AF_INET, SOCK_STREAM, 0)
    defer { close(descriptor) }
    var address = try #require(socketAddress("127.0.0.1", port: port))
    let result = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
    }
    if result == 0 { return port }
  }
  throw POSIXError(.EADDRINUSE)
}

/// Returns `nil` if `address` isn't an IPv4 address.
private func socketAddress(_ address: String, port: Int) -> sockaddr_in? {
  var socketAddress = sockaddr_in()
  socketAddress.sin_family = sa_family_t(AF_INET)
  socketAddress.sin_port = in_port_t(port).bigEndian
  guard inet_pton(AF_INET, address, &socketAddress.sin_addr) == 1 else { return nil }
  return socketAddress
}

/// Opens a TCP connection, or returns `nil` if it is refused or takes over a second. The caller closes it.
func tcpConnection(to address: String, port: Int) -> Int32? {
  guard var socketAddress = socketAddress(address, port: port) else { return nil }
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
