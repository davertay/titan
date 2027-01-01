import Foundation

/// A lock that the system releases when the process ends, however it ends.
final class FileLock: Sendable {
  private let descriptor: Int32

  /// Returns `nil` if the lock is already held, by this process or another.
  init?(path: String) throws {
    // `O_CLOEXEC` keeps hosts from inheriting the lock, because one can outlive a crashed daemon.
    descriptor = open(path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
    guard descriptor >= 0 else { throw currentPOSIXError() }
    guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
      let error = currentPOSIXError()
      // A failed initializer still runs `deinit`, which closes the file.
      guard error.code == .EWOULDBLOCK else { throw error }
      return nil
    }
  }

  deinit {
    if descriptor >= 0 { close(descriptor) }
  }

  func release() {
    flock(descriptor, LOCK_UN)
  }
}

func currentPOSIXError() -> POSIXError {
  POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
}
