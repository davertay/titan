import Foundation
import Logging
import Synchronization

/// Copies one host's stderr to the daemon's log, line by line.
final class HostErrorLog: Sendable {
  /// A longer line is logged in pieces, so that a host can't fill the daemon's memory.
  static let maxLineLength = 1 << 13

  private let credentials: HostCredentials
  private let logger: Logger
  private let pending = Mutex(Data())

  init(credentials: HostCredentials, logger: Logger) {
    self.credentials = credentials
    self.logger = logger
  }

  /// Reads until every process holding the other end has closed it.
  func drain(_ stderr: FileHandle) {
    // Until the end, the handler's reference to the handle keeps it open.
    stderr.readabilityHandler = { _ in
      let data = stderr.availableData
      if data.isEmpty { stderr.readabilityHandler = nil }
      self.append(data, isLast: data.isEmpty)
    }
  }

  private func append(_ data: Data, isLast: Bool) {
    pending.withLock { pending in
      pending.append(data)
      var lines = pending.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false)
      let rest = lines.removeLast()
      lines.forEach(log)
      if isLast {
        log(rest)
        pending = Data()
      } else if rest.count >= Self.maxLineLength {
        // Redact first: the end of a whole token can also be the start of another.
        let redacted = redact(rest)
        let held = lengthOfTokenStart(endingIn: redacted)
        log(redacted.dropLast(held))
        pending = Data(redacted.suffix(held))
      } else {
        pending = Data(rest)
      }
    }
  }

  private func redact(_ line: Data) -> Data {
    let token = Data(credentials.token.rawValue.utf8)
    var line = line
    while let range = line.range(of: token) {
      line.replaceSubrange(range, with: Data("<token>".utf8))
    }
    return line
  }

  /// The length of the longest incomplete token that `text` ends with.
  private func lengthOfTokenStart(endingIn text: Data) -> Int {
    let token = credentials.token.rawValue.utf8
    return (1..<token.count).last { text.suffix($0).elementsEqual(token.prefix($0)) } ?? 0
  }

  private func log(_ line: Data) {
    let text = String(decoding: redact(line), as: UTF8.self)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return }
    logger.info("Host stderr: \(text)", metadata: ["session": "\(credentials.sessionID)"])
  }
}
