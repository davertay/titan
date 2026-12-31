import ClientProtocol
import Foundation
import Testing

@testable import DaemonClient

@Suite
final class ClientSettingsTests {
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
  func environmentTakesPriorityOverFile() throws {
    try Data("from-file".utf8).write(to: file.url)
    let settings = try ConnectionSettings.forClient(environment: ["TITAN_CLIENT_TOKEN": "from-environment"], tokenFile: file)
    #expect(settings.token == ClientToken(rawValue: "from-environment"))
  }

  @Test
  func readsFileWithoutTokenInEnvironment() throws {
    try Data("from-file".utf8).write(to: file.url)
    let settings = try ConnectionSettings.forClient(environment: ["TITAN_PORT": "9000"], tokenFile: file)
    #expect(settings == ConnectionSettings(port: 9000, token: ClientToken(rawValue: "from-file")!))
  }

  @Test
  func reportsMissingToken() async throws {
    let error = await #expect(throws: DaemonClientError.self) { try await DaemonClient.connect(environment: [:], tokenFile: self.file) }
    #expect(error == .missingToken(path: file.path))
    #expect(error?.localizedDescription.contains("TITAN_CLIENT_TOKEN") == true)
    #expect(error?.localizedDescription.contains(file.path) == true)
  }

  @Test
  func reportsEmptyFile() async throws {
    try Data().write(to: file.url)
    await #expect(throws: ClientTokenFileError.empty(path: file.path)) {
      try await DaemonClient.connect(environment: [:], tokenFile: self.file)
    }
  }
}
