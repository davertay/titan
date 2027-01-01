import Foundation
import HostProtocol
import JSONCoding
import Testing

struct Example: CustomTestStringConvertible {
  enum Folder: String {
    case known, unknown, invalid
  }

  enum Direction: String, CaseIterable {
    case daemonToHost = "daemon-to-host"
    case hostToDaemon = "host-to-daemon"
  }

  struct NoExamples: Error {
    var folder: URL
  }

  var direction: Direction
  var name: String
  var data: Data

  var testDescription: String { "\(direction.rawValue)/\(name)" }

  static func all(in folder: Folder) throws -> [Example] {
    try Direction.allCases.flatMap { direction in
      let url = directory(folder, direction)
      let files = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
        .filter { $0.pathExtension == "json" }
        .sorted { $0.path < $1.path }
      guard !files.isEmpty else { throw NoExamples(folder: url) }
      return try files.map { Example(direction: direction, name: $0.lastPathComponent, data: try Data(contentsOf: $0)) }
    }
  }

  static func data(_ folder: Folder, _ direction: Direction, _ name: String) throws -> Data {
    try Data(contentsOf: directory(folder, direction).appending(path: "\(name).json"))
  }

  private static func directory(_ folder: Folder, _ direction: Direction) -> URL {
    URL(filePath: #filePath)
      .appending(path: "../../../../protocol/examples/\(folder.rawValue)/\(direction.rawValue)")
      .standardizedFileURL
  }

  func decode() throws -> Decoded {
    switch direction {
    case .daemonToHost:
      let message = try JSONDecoder().decode(DaemonMessage.self, from: data)
      return Decoded(encoded: try JSONValue(encoding: message), hasUnknown: message.hasUnknown)
    case .hostToDaemon:
      let message = try JSONDecoder().decode(HostMessage.self, from: data)
      return Decoded(encoded: try JSONValue(encoding: message), hasUnknown: message.hasUnknown)
    }
  }
}

struct Decoded {
  var encoded: JSONValue
  var hasUnknown: Bool
}

// These switches have no default, so a new case has to be considered here.

extension DaemonMessage {
  var hasUnknown: Bool {
    switch self {
    case .command(let message): message.command.hasUnknown
    case .resume, .acknowledgement, .heartbeat: false
    case .unknown: true
    }
  }
}

extension HostMessage {
  var hasUnknown: Bool {
    switch self {
    case .register, .heartbeat: false
    case .event(let message): message.event.hasUnknown
    case .diagnostic(let message): message.severity.hasUnknown
    case .unknown: true
    }
  }
}

extension DiagnosticSeverity {
  var hasUnknown: Bool {
    switch self {
    case .warning, .error: false
    case .unknown: true
    }
  }
}

extension HostCommand {
  var hasUnknown: Bool {
    switch self {
    case .startSession, .sendPrompt: false
    case .unknown: true
    }
  }
}

extension HostEvent {
  var hasUnknown: Bool {
    switch self {
    case .sessionStarted, .textDelta: false
    case .turnEnd(let event): event.reason.hasUnknown
    case .error(let event): event.code.hasUnknown
    case .unknown: true
    }
  }
}

extension TurnEndReason {
  var hasUnknown: Bool {
    switch self {
    case .completed: false
    case .unknown: true
    }
  }
}

extension ErrorCode {
  var hasUnknown: Bool {
    switch self {
    case .unsupportedCommand, .invalidCommand, .driverFailed: false
    case .unknown: true
    }
  }
}
