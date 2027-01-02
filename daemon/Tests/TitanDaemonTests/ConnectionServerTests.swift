import ClientProtocol
import Clocks
import CustomDump
import DaemonClient
import DependenciesTestSupport
import Foundation
import Testing

@testable import TitanDaemon

private let clock = TestClock()

@Suite(
  .dependencies {
    $0.continuousClock = clock
    $0.uuid = .incrementing
  },
  .timeLimit(.minutes(1))
)
struct ConnectionServerTests {
  @Test
  func reportsStatusToClient() async throws {
    let status = try await withDaemon { port in
      await clock.advance(by: .milliseconds(192_900))
      let client = try await DaemonClient(settings: ConnectionSettings(port: port, token: testToken))
      return try await client.status()
    }
    expectNoDifference(
      status,
      DaemonStatus(version: Daemon.version, pid: Int(ProcessInfo.processInfo.processIdentifier), uptime: 192, clients: 1, hosts: 0)
    )
  }

  @Test(arguments: [nil, "Bearer wrong-token", "Bearer ", "correct-token", "Basic correct-token", "Bearer host-token"])
  func refusesClientUpgradeWithoutValidToken(authorization: String?) async throws {
    try await withDaemon(hostTokens: storeWithTestToken()) { port in
      #expect(await upgradeStatus(path: "/client", port: port, authorization: authorization) == 401)
    }
  }

  @Test(arguments: [nil, "Bearer wrong-token", "Bearer invalid token", "Bearer ", "host-token", "Basic host-token", "Bearer correct-token"])
  func refusesHostUpgradeWithoutValidToken(authorization: String?) async throws {
    try await withDaemon(hostTokens: storeWithTestToken()) { port in
      #expect(await upgradeStatus(path: "/host", port: port, authorization: authorization) == 401)
    }
  }

  @Test
  func acceptsHostTokenAddedWhileRunning() async throws {
    let hostTokens = InMemoryHostTokenStore()
    try await withDaemon(hostTokens: hostTokens) { port in
      #expect(await upgradeStatus(path: "/host", port: port, authorization: "Bearer host-token") == 401)
      hostTokens.add(testHostToken.hash, for: idleHostSession())
      #expect(await upgradeStatus(path: "/host", port: port, authorization: "Bearer host-token") == 101)
    }
  }

  @Test
  func closesHostConnectionAfterUnparseableFirstMessage() async throws {
    try await withDaemon(hostTokens: storeWithTestToken()) { port in
      let host = URLSession.shared.webSocketTask(with: request(path: "/host", port: port, authorization: "Bearer host-token"))
      host.resume()
      try await host.send(.string("not a registration"))
      await #expect(throws: (any Error).self) { try await host.receive() }
      #expect(host.closeCode == .invalidFramePayloadData)
    }
  }

  @Test
  func countsDropWhenConnectionsCloseNormally() async throws {
    try await withDaemon(hostTokens: storeWithTestToken()) { port in
      let client = try await DaemonClient(settings: ConnectionSettings(port: port, token: testToken))
      let others = [("/client", "Bearer correct-token"), ("/host", "Bearer host-token")]
        .map { path, authorization in
          URLSession.shared.webSocketTask(with: request(path: path, port: port, authorization: authorization))
        }
      others.forEach { $0.resume() }
      try await waitForCounts(clients: 2, hosts: 1, from: client)
      // The daemon counts a connection before URLSession has finished opening it, and closing it that early sends no close.
      for other in others { try await other.waitForPong() }
      others.forEach { $0.cancel(with: .normalClosure, reason: nil) }
      try await waitForCounts(clients: 1, hosts: 0, from: client)
    }
  }

  @Test
  func countsDropWhenConnectionsAreLost() async throws {
    try await withDaemon(hostTokens: storeWithTestToken()) { port in
      let client = try await DaemonClient(settings: ConnectionSettings(port: port, token: testToken))
      let others = [
        try await silentWebSocket(path: "/client", port: port, token: "correct-token"),
        try await silentWebSocket(path: "/host", port: port, token: "host-token"),
      ]
      try await waitForCounts(clients: 2, hosts: 1, from: client)
      others.forEach { _ = close($0) }
      try await waitForCounts(clients: 1, hosts: 0, from: client)
    }
  }

  @Test(arguments: ["/client", "/host"])
  func refusesPlainRequestWithoutValidToken(path: String) async throws {
    try await withDaemon { port in
      let url = try #require(URL(string: "http://127.0.0.1:\(port)\(path)"))
      let (_, response) = try await URLSession.shared.data(from: url)
      #expect((response as? HTTPURLResponse)?.statusCode == 401)
    }
  }

  @Test
  func tellsClientItsTokenWasRefused() async throws {
    try await withDaemon { port in
      let settings = ConnectionSettings(port: port, token: ClientToken(rawValue: "wrong-token")!)
      await #expect(throws: DaemonClientError.tokenRefused) { try await DaemonClient(settings: settings) }
    }
  }

  @Test
  func badRequestsGetErrorsAndConnectionStaysOpen() async throws {
    try await withDaemon { port in
      let task = URLSession.shared.webSocketTask(with: request(path: "/client", port: port, authorization: "Bearer correct-token"))
      task.resume()
      defer { task.cancel(with: .normalClosure, reason: nil) }

      let failures: [(request: String, id: String?, code: ErrorCode)] = [
        (#"{"type":"query","id":"q1","query":{"type":"later"}}"#, "q1", .unsupported),
        (#"{"type":"later","id":"q2"}"#, "q2", .unsupported),
        (#"{"type":"command","id":"c1","command":{"type":"later"}}"#, "c1", .unsupported),
        (#"{"type":"command","id":"c2","command":{"type":"sendPrompt"}}"#, "c2", .invalid),
        (#"{"type":"query","id":"q3"}"#, "q3", .invalid),
        ("not json", nil, .invalid),
      ]
      for expected in failures {
        guard case .error(let failure) = try await exchange(expected.request, on: task) else {
          Issue.record("Expected an error reply to \(expected.request)")
          continue
        }
        #expect(failure.id == expected.id)
        #expect(failure.code == expected.code)
      }

      guard case .reply(let reply) = try await exchange(#"{"type":"query","id":"q4","query":{"type":"status"}}"#, on: task) else {
        Issue.record("Expected a status reply")
        return
      }
      #expect(reply.id == "q4")
    }
  }

  @Test
  func listensOnLoopbackOnly() async throws {
    try await withDaemon { port in
      let loopback = try #require(tcpConnection(to: "127.0.0.1", port: port))
      close(loopback)
      for address in externalAddresses() {
        let connection = tcpConnection(to: address, port: port)
        #expect(connection == nil, "Reachable on \(address)")
        connection.map { _ = close($0) }
      }
    }
  }

  @Test
  func shutsDownWithIdleConnection() async throws {
    let connection = try await withDaemon { port in
      let connection = try #require(tcpConnection(to: "127.0.0.1", port: port))
      // A served request proves the server has accepted the earlier connection too.
      _ = try await DaemonClient(settings: ConnectionSettings(port: port, token: testToken)).status()
      return connection
    }
    close(connection)
  }

  @Test
  func shutsDownWithHostConnected() async throws {
    let (host, receiving) = try await withDaemon(hostTokens: storeWithTestToken()) { port in
      let host = URLSession.shared.webSocketTask(with: request(path: "/host", port: port, authorization: "Bearer host-token"))
      host.resume()
      try await host.sendPing()
      // URLSession answers the daemon's close only while something is receiving.
      let receiving = Task { try await host.receive() }
      return (host, receiving)
    }
    await #expect(throws: (any Error).self) { try await receiving.value }
    #expect(host.closeCode == .normalClosure)
  }

  @Test(arguments: [("/client", "correct-token", 2, 0), ("/host", "host-token", 1, 1)])
  func shutsDownWithPeerThatStoppedResponding(path: String, token: String, clients: Int, hosts: Int) async throws {
    let peer = try await withDaemon(hostTokens: storeWithTestToken()) { port in
      let peer = try await silentWebSocket(path: path, port: port, token: token)
      let client = try await DaemonClient(settings: ConnectionSettings(port: port, token: testToken))
      try await waitForCounts(clients: clients, hosts: hosts, from: client)
      return peer
    }
    close(peer)
  }

  private func storeWithTestToken() -> InMemoryHostTokenStore {
    let store = InMemoryHostTokenStore()
    store.add(testHostToken.hash, for: idleHostSession())
    return store
  }

  /// Runs until the suite's time limit if the counts never match.
  private func waitForCounts(clients: Int, hosts: Int, from client: DaemonClient) async throws {
    while true {
      let status = try await client.status()
      if status.clients == clients, status.hosts == hosts { return }
      try await Task.sleep(for: .milliseconds(5))
    }
  }

  private func exchange(_ request: String, on task: URLSessionWebSocketTask) async throws -> ClientReply {
    try await task.send(.string(request))
    guard case .string(let text) = try await task.receive() else { throw URLError(.cannotParseResponse) }
    return try JSONDecoder().decode(ClientReply.self, from: Data(text.utf8))
  }
}

extension URLSessionWebSocketTask {
  fileprivate func waitForPong() async throws {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
      sendPing { error in
        if let error { continuation.resume(throwing: error) } else { continuation.resume() }
      }
    }
  }
}
