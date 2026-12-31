import ClientProtocol
import Foundation

extension ClientTokenFile {
  /// Returns the token in the file. If there is no file, creates one with a new token.
  func readOrCreate() throws -> ClientToken {
    if let token = try read() { return token }
    do {
      try create(holding: .random())
    } catch {
      throw DaemonError.tokenFileNotCreated(path: path, reason: error.localizedDescription)
    }
    // Another daemon may have created the file first, so use whichever token is there now.
    guard let token = try read() else {
      throw DaemonError.tokenFileNotCreated(path: path, reason: "The file is missing after it was created.")
    }
    return token
  }

  /// Leaves a file that already exists as it is. The file appears complete or not at all, and is always private to the user.
  private func create(holding token: ClientToken) throws {
    let folder = url.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])

    let draft = folder.appending(path: ".\(url.lastPathComponent)-\(UUID().uuidString)", directoryHint: .notDirectory)
      .path(percentEncoded: false)
    let descriptor = open(draft, O_WRONLY | O_CREAT | O_EXCL, 0o600)
    guard descriptor >= 0 else { throw currentPOSIXError() }
    defer { unlink(draft) }
    let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    try handle.write(contentsOf: Data(token.rawValue.utf8))
    try handle.synchronize()
    try handle.close()

    // Unlike a rename, a link never replaces an existing file.
    guard link(draft, path) == 0 || errno == EEXIST else { throw currentPOSIXError() }
  }
}

extension ClientToken {
  /// Makes a token from 256 bits of secure random data.
  static func random() -> Self {
    var generator = SystemRandomNumberGenerator()
    let bytes = (0..<32).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
    guard let token = Self(rawValue: bytes.map { String(format: "%02x", $0) }.joined()) else {
      preconditionFailure("Hex digits are always a valid token")
    }
    return token
  }
}

private func currentPOSIXError() -> POSIXError {
  POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
}
