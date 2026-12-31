import Foundation
import Testing

@testable import TitanDaemon

@Suite(.timeLimit(.minutes(1)))
struct HostErrorLogTests {
  private let log = LogRecorder()
  private let stderr = Pipe()

  @Test(arguments: [1, 32, 63])
  func neverLogsTokenSplitAcrossCut(split: Int) async throws {
    let token = HostToken.random()
    let filler = filler(leaving: split)
    drain(token)
    try write(filler + token.rawValue.prefix(split))
    try await log.waitFor(filler)
    try write(token.rawValue.dropFirst(split) + " end")
    try stderr.fileHandleForWriting.close()
    try await log.waitFor("end")
    #expect(loggedLines == [filler, "<token> end"])
  }

  @Test
  func neverLogsTokenEndingAtCut() async throws {
    // Its end is also its start, so holding back text before redacting would split it.
    let token = try #require(HostToken(rawValue: String(repeating: "a", count: 64)))
    let filler = filler(leaving: 64)
    drain(token)
    try write(filler + token.rawValue)
    try await log.waitFor(filler)
    try write("end\n")
    try await log.waitFor("end")
    #expect(loggedLines == [filler + "<token>", "end"])
  }

  @Test(arguments: ["", "\n", " end"])
  func logsTextHeldBackAtCut(rest: String) async throws {
    let token = HostToken.random()
    let start = String(token.rawValue.prefix(10))
    let filler = filler(leaving: start.count)
    drain(token)
    try write(filler + start)
    try await log.waitFor(filler)
    try write(rest)
    try stderr.fileHandleForWriting.close()
    try await log.waitFor("Host stderr", lines: 2)
    #expect(loggedLines == [filler, start + rest.trimmingCharacters(in: .newlines)])
  }

  private var loggedLines: [String] {
    log.text.split(separator: "\n")
      .map {
        String($0.replacing("info Host stderr: ", with: "").replacing(#" ["session": s1]"#, with: ""))
      }
  }

  private func filler(leaving count: Int) -> String {
    String(repeating: "x", count: HostErrorLog.maxLineLength - count)
  }

  private func drain(_ token: HostToken) {
    var logger = log.logger
    logger[metadataKey: "session"] = "s1"
    HostErrorLog(token: token, logger: logger).drain(stderr.fileHandleForReading)
  }

  private func write(_ text: some StringProtocol) throws {
    try stderr.fileHandleForWriting.write(contentsOf: Data(text.utf8))
  }
}
