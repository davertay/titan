import Dependencies
import Foundation
import SQLiteData
import os

/// An event that the copy can't take. Leaves out its payload, and any error that could quote it.
public struct UnappliedEvent: Error, Hashable, Sendable, LocalizedError {
  public enum Problem: Hashable, Sendable {
    /// The daemon is newer than this client.
    case unknownType
    /// A bug in the event's type or the shared tables.
    case failed
  }

  public var sequence: Int
  /// The name of the event's type.
  public var name: String
  public var problem: Problem

  public var errorDescription: String? {
    switch problem {
    case .unknownType: "This version of Titan doesn't know the type of event \(sequence), \(name)."
    case .failed: "Can't apply event \(sequence), \(name), to the copy of the Titan daemon's data."
    }
  }

  /// - Parameter error: What went wrong, if the type is known.
  func report(_ error: (any Error)? = nil) {
    switch problem {
    case .unknownType:
      Logger(subsystem: "com.handinclaw.titan", category: "DaemonSync")
        .error("Stopped syncing: \(localizedDescription, privacy: .public)")
    case .failed:
      reportIssue("Stopped syncing: \(localizedDescription) \(error.map(Self.summary) ?? "")")
    }
  }

  /// Describes an error without the values that its own description may quote from the payload.
  private static func summary(of error: any Error) -> String {
    switch error {
    case DecodingError.typeMismatch(_, let context): "Wrong type at \(path(context))."
    case DecodingError.valueNotFound(_, let context): "No value at \(path(context))."
    case DecodingError.keyNotFound(let key, let context): "No key \(key.stringValue) at \(path(context))."
    case DecodingError.dataCorrupted(let context): "Invalid value at \(path(context))."
    case let error as DatabaseError: "SQLite error \(error.extendedResultCode.rawValue): \(error.message ?? "no message")"
    default: String(reflecting: type(of: error))
    }
  }

  private static func path(_ context: DecodingError.Context) -> String {
    "/" + context.codingPath.map(\.stringValue).joined(separator: "/")
  }
}
