import Dependencies

@testable import DaemonSync

func makeSyncClient(_ copy: SyncedCopy, clock: any Clock<Duration>, connect: @escaping SyncClient.Connect) -> SyncClient {
  withDependencies {
    $0.continuousClock = clock
  } operation: {
    SyncClient(copy: copy, connect: connect)
  }
}
