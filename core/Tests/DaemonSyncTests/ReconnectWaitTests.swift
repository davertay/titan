import Testing

@testable import DaemonSync

@Suite
struct ReconnectWaitTests {
  @Test
  func keepsGrowingWhileStuckAfterSameEvent() {
    var wait = ReconnectWait()
    wait.connectionEnded(.stuck(after: 1))
    #expect(wait.next() == .milliseconds(250))
    // A failed attempt in between.
    #expect(wait.next() == .milliseconds(500))
    wait.connectionEnded(.stuck(after: 1))
    #expect(wait.next() == .milliseconds(1000))
  }

  @Test(arguments: [ReconnectWait.ConnectionEnd.dropped, .stuck(after: 2)])
  func startsShortOnceNoLongerStuckAfterSameEvent(end: ReconnectWait.ConnectionEnd) {
    var wait = ReconnectWait()
    wait.connectionEnded(.stuck(after: 1))
    _ = wait.next()
    wait.connectionEnded(end)
    #expect(wait.next() == ReconnectWait.shortest)
  }

  @Test
  func startsShortAfterEachDroppedConnection() {
    var wait = ReconnectWait()
    for _ in 0..<2 {
      wait.connectionEnded(.dropped)
      #expect(wait.next() == ReconnectWait.shortest)
    }
  }
}
