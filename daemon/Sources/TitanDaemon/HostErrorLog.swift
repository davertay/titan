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
      if isLast || rest.count >= Self.maxLineLength {
        log(rest)
        pending = Data()
      } else {
        pending = Data(rest)
      }
    }
  }

  private func log(_ line: Data) {
    let text = String(decoding: line, as: UTF8.self)
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .replacingOccurrences(of: credentials.token.rawValue, with: "<token>")
    guard !text.isEmpty else { return }
    logger.info("Host stderr: \(text)", metadata: ["session": "\(credentials.sessionID)"])
  }
}
