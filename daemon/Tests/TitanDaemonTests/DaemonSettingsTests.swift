import ClientProtocol
import Foundation
import Testing

@testable import TitanDaemon

@Suite
final class DaemonSettingsTests {
  private let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  private let file: ClientTokenFile

  init() {
    file = ClientTokenFile(url: folder.appending(path: "Titan/client-token"))
  }

  deinit {
    try? FileManager.default.removeItem(at: folder)
  }

  @Test(arguments: [true, false])
  func tokenInEnvironmentWritesNothing(generateToken: Bool) throws {
    let settings = try settings(environment: ["TITAN_CLIENT_TOKEN": "from-environment"], generateToken: generateToken)
    #expect(settings.token == ClientToken(rawValue: "from-environment"))
    #expect(!FileManager.default.fileExists(atPath: folder.path))
  }

  @Test
  func tokenInEnvironmentTakesPriorityOverFile() throws {
    let generated = try settings(generateToken: true).token
    let settings = try settings(environment: ["TITAN_CLIENT_TOKEN": "from-environment"], generateToken: true)
    #expect(settings.token == ClientToken(rawValue: "from-environment"))
    #expect(try file.read() == generated)
  }

  @Test
  func createsPrivateFileAndFolder() throws {
    let token = try settings(generateToken: true).token
    #expect(try file.read() == token)
    #expect(token.rawValue.count == 64)
    #expect(try permissions(file.path) == 0o600)
    #expect(try permissions(file.url.deletingLastPathComponent().path) == 0o700)
    #expect(try filesInFolder() == ["client-token"])
  }

  @Test
  func reusesFile() throws {
    let first = try settings(generateToken: true).token
    let second = try settings(generateToken: true).token
    #expect(first == second)
  }

  @Test
  func eachNewFileHasItsOwnToken() throws {
    let first = try settings(generateToken: true).token
    try FileManager.default.removeItem(at: file.url)
    let second = try settings(generateToken: true).token
    #expect(first != second)
  }

  @Test
  func daemonsStartedTogetherAgreeOnToken() async throws {
    let tokens = try await withThrowingTaskGroup(of: ClientToken.self) { group in
      for _ in 0..<20 {
        group.addTask { [file] in try file.readOrCreate() }
      }
      return try await group.reduce(into: Set()) { $0.insert($1) }
    }
    #expect(tokens.count == 1)
    #expect(try filesInFolder() == ["client-token"])
  }

  @Test(arguments: [[:], ["TITAN_CLIENT_TOKEN": ""]])
  func refusesToStartWithoutTokenOrFlag(environment: [String: String]) throws {
    _ = try settings(generateToken: true)
    let error = #expect(throws: DaemonError.self) { try self.settings(environment: environment, generateToken: false) }
    #expect(error == .missingToken)
    #expect(error?.localizedDescription.contains("TITAN_CLIENT_TOKEN") == true)
    #expect(error?.localizedDescription.contains("--generate-token") == true)
  }

  @Test
  func keepsAndReportsEmptyFile() throws {
    try FileManager.default.createDirectory(at: file.url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data().write(to: file.url)
    #expect(throws: ClientTokenFileError.empty(path: file.path)) { try self.settings(generateToken: true) }
    #expect(try Data(contentsOf: file.url).isEmpty)
  }

  @Test
  func reportsFileThatCannotBeCreated() throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o500])
    let error = #expect(throws: DaemonError.self) { try self.settings(generateToken: true) }
    guard case .tokenFileNotCreated(file.path, _) = error else {
      Issue.record("Unexpected error: \(String(describing: error))")
      return
    }
    #expect(error?.localizedDescription.contains(file.path) == true)
  }

  private func settings(environment: [String: String] = [:], generateToken: Bool) throws -> ConnectionSettings {
    try .forDaemon(environment: environment, generateToken: generateToken, tokenFile: file)
  }

  private func permissions(_ path: String) throws -> Int? {
    try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int
  }

  private func filesInFolder() throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: file.url.deletingLastPathComponent().path)
  }
}
