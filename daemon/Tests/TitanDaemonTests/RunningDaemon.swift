import ClientProtocol
import Foundation
import Logging
import ServiceLifecycle
import TitanDaemon

let testToken = ClientToken(rawValue: "correct-token")!

/// Runs a daemon on a free port for the length of `body`, then shuts it down and waits for it to stop.
func withDaemon<Result: Sendable>(_ body: (Int) async throws -> Result) async throws -> Result {
  let (ports, continuation) = AsyncStream<Int>.makeStream()
  let logger = Logger(label: "test") { _ in SwiftLogNoOpLogHandler() }
  let daemon = Daemon(settings: ConnectionSettings(port: 0, token: testToken), logger: logger) { continuation.yield($0) }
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

func clientRequest(port: Int, authorization: String?) -> URLRequest {
  var request = URLRequest(url: URL(string: "ws://127.0.0.1:\(port)/client")!)
  request.setValue(authorization, forHTTPHeaderField: "Authorization")
  return request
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
