import Dependencies
import Foundation

@testable import DaemonSync

/// A client whose copy in the folder has only the notes. Making another one reopens the same copy.
func makeSyncClient(
  in folder: TemporaryFolder,
  clock: any Clock<Duration>,
  date: DateGenerator = .constant(Date(timeIntervalSince1970: 0)),
  connect: @escaping SyncClient.Connect
) throws -> SyncClient {
  let copy = try SyncedCopy(file: folder.file("copy.sqlite"), eventTypes: [NoteAdded.self]) { $0.registerNotes() }
  return withDependencies {
    $0.continuousClock = clock
    $0.date = date
    $0.uuid = .incrementing
  } operation: {
    SyncClient(copy: copy, connect: connect)
  }
}
