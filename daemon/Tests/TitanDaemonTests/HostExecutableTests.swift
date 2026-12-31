import Foundation
import Testing

@testable import TitanDaemon

@Suite
final class HostExecutableTests {
  private let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  private let daemon: URL

  init() throws {
    daemon = folder.appending(path: "titand")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }

  deinit {
    try? FileManager.default.removeItem(at: folder)
  }

  @Test
  func variableTakesPriority() throws {
    let chosen = try addFile("chosen")
    try addFile("harness-host")
    let host = try HostExecutable(environment: ["TITAN_HOST_EXECUTABLE": chosen.path], daemon: daemon)
    #expect(host.url.path == chosen.path)
  }

  @Test(arguments: [[:], ["TITAN_HOST_EXECUTABLE": ""]])
  func defaultsToFileNextToDaemon(environment: [String: String]) throws {
    let neighbour = try addFile("harness-host")
    let host = try HostExecutable(environment: environment, daemon: daemon)
    #expect(host.url.resolvingSymlinksInPath() == neighbour.resolvingSymlinksInPath())
  }

  @Test
  func findsFileNextToSymlinkedDaemon() throws {
    let neighbour = try addFile("harness-host")
    try addFile("titand")
    let link = folder.appending(path: "bin/titand")
    try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: daemon)
    let host = try HostExecutable(environment: [:], daemon: link)
    #expect(host.url.resolvingSymlinksInPath() == neighbour.resolvingSymlinksInPath())
  }

  @Test
  func reportsMissingHost() throws {
    let error = #expect(throws: HostExecutableError.missing) { try HostExecutable(environment: [:], daemon: self.daemon) }
    #expect(error?.localizedDescription.contains("TITAN_HOST_EXECUTABLE") == true)
    try addFile("harness-host", permissions: 0o600)
    #expect(throws: HostExecutableError.missing) { try HostExecutable(environment: [:], daemon: self.daemon) }
  }

  @Test
  func reportsUnusableVariableInsteadOfFallingBack() throws {
    try addFile("harness-host")
    let plainFile = try addFile("plain", permissions: 0o600)
    for path in [plainFile.path, folder.path, folder.appending(path: "gone").path] {
      let error = #expect(throws: HostExecutableError.unusable(path: path)) {
        try HostExecutable(environment: ["TITAN_HOST_EXECUTABLE": path], daemon: self.daemon)
      }
      #expect(error?.localizedDescription.contains("TITAN_HOST_EXECUTABLE") == true)
      #expect(error?.localizedDescription.contains(path) == true)
    }
  }

  @discardableResult
  private func addFile(_ name: String, permissions: Int = 0o700) throws -> URL {
    let file = folder.appending(path: name)
    try Data().write(to: file)
    try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: file.path)
    return file
  }
}
