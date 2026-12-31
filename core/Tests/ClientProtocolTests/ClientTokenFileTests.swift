import ClientProtocol
import Foundation
import Testing

@Suite
final class ClientTokenFileTests {
  private let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  private let file: ClientTokenFile

  init() throws {
    file = ClientTokenFile(url: folder.appending(path: "client-token"))
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }

  deinit {
    try? FileManager.default.removeItem(at: folder)
  }

  @Test
  func standardLocation() {
    #expect(ClientTokenFile.standard.path.hasSuffix("/Library/Application Support/Titan/client-token"))
  }

  @Test
  func missingFileHasNoToken() throws {
    #expect(try file.read() == nil)
  }

  @Test(arguments: ["secret", "secret\n"])
  func readsToken(contents: String) throws {
    try write(contents)
    #expect(try file.read() == ClientToken(rawValue: "secret"))
  }

  @Test(arguments: ["", "\n"])
  func refusesEmptyFile(contents: String) throws {
    try write(contents)
    let error = #expect(throws: ClientTokenFileError.self) { try self.file.read() }
    #expect(error == .empty(path: file.path))
    #expect(error?.localizedDescription.contains(file.path) == true)
  }

  @Test
  func refusesInvalidTokenWithoutRevealingIt() throws {
    try write("two words")
    let error = #expect(throws: ClientTokenFileError.self) { try self.file.read() }
    #expect(error == .invalid(path: file.path))
    #expect(error?.localizedDescription.contains(file.path) == true)
    #expect(error?.localizedDescription.contains("two words") == false)
  }

  @Test
  func reportsUnreadableFile() throws {
    try write("secret")
    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
    let error = #expect(throws: ClientTokenFileError.self) { try self.file.read() }
    guard case .unreadable(file.path, _) = error else {
      Issue.record("Unexpected error: \(String(describing: error))")
      return
    }
    #expect(error?.localizedDescription.contains(file.path) == true)
  }

  private func write(_ contents: String) throws {
    try Data(contents.utf8).write(to: file.url)
  }
}
