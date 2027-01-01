import ClientProtocol
import Foundation

/// The daemon's decision not to do what a command asks. Sending the same command ID again gets the same refusal.
public struct CommandRefusal: Error, Codable, Hashable, LocalizedError {
  public var code: ErrorCode
  public var message: String

  public init(code: ErrorCode, message: String) {
    self.code = code
    self.message = message
  }

  public var errorDescription: String? { message }
}
