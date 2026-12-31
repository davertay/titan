import ClientProtocol
import Clocks
import CustomDump
import DaemonClient
import DependenciesTestSupport
import Foundation
import Testing
import TitanDaemon

private let clock = TestClock()

@Suite(
  .dependencies {
    $0.continuousClock = clock
    $0.uuid = .incrementing
  },
  .timeLimit(.minutes(1))
)
struct ClientServerTests {
  @Test
  func reportsStatusToClient() async throws {
    let status = try await withDaemon { port in
      await clock.advance(by: .milliseconds(192_900))
      let client = try await DaemonClient(settings: ConnectionSettings(port: port, token: testToken))
      return try await client.status()
    }
    expectNoDifference(
      status,
      DaemonStatus(version: Daemon.version, pid: Int(ProcessInfo.processInfo.processIdentifier), uptime: 192)
    )
  }

  @Test(arguments: [nil, "Bearer wrong-token", "Bearer ", "correct-token", "Basic correct-token"])
  func refusesUpgradeWithoutValidToken(authorization: String?) async throws {
    try await withDaemon { port in
      let task = URLSession.shared.webSocketTask(with: clientRequest(port: port, authorization: authorization))
      task.resume()
      await #expect(throws: (any Error).self) { try await task.receive() }
      #expect((task.response as? HTTPURLResponse)?.statusCode == 401)
    }
  }

  @Test
  func refusesPlainRequestWithoutValidToken() async throws {
    try await withDaemon { port in
      let url = try #require(URL(string: "http://127.0.0.1:\(port)/client"))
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
      let task = URLSession.shared.webSocketTask(with: clientRequest(port: port, authorization: "Bearer correct-token"))
      task.resume()
      defer { task.cancel(with: .normalClosure, reason: nil) }

      let failures: [(request: String, id: String?, code: ErrorCode)] = [
        (#"{"type":"query","id":"q1","query":{"type":"later"}}"#, "q1", .unsupported),
        (#"{"type":"later","id":"q2"}"#, "q2", .unsupported),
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

  private func exchange(_ request: String, on task: URLSessionWebSocketTask) async throws -> ClientReply {
    try await task.send(.string(request))
    guard case .string(let text) = try await task.receive() else { throw URLError(.cannotParseResponse) }
    return try JSONDecoder().decode(ClientReply.self, from: Data(text.utf8))
  }
}
