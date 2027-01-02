import Foundation
import Testing

@testable import DaemonStore

@Suite
struct FileLockTests {
  @Test
  func droppingLockReleasesItWhileDescriptorIsShared() throws {
    let path = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).path
    defer { try? FileManager.default.removeItem(atPath: path) }
    var lock = try FileLock(path: path)
    let shared = dup(try #require(lock).descriptor)
    defer { close(shared) }
    #expect(shared >= 0)
    #expect(try FileLock(path: path) == nil)

    lock = nil
    #expect(try FileLock(path: path) != nil)
  }
}
