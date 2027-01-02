import Synchronization

/// A value that any number of tasks can follow.
final class ObservedValue<Value: Equatable & Sendable>: Sendable {
  private struct Storage {
    var value: Value
    var isFinished = false
    var observers: [Int: AsyncStream<Value>.Continuation] = [:]
    var lastID = 0
  }

  private let storage: Mutex<Storage>

  init(_ value: Value) {
    storage = Mutex(Storage(value: value))
  }

  var value: Value { storage.withLock { $0.value } }

  func set(_ value: Value) {
    storage.withLock { storage in
      guard value != storage.value else { return }
      storage.value = value
      for observer in storage.observers.values { observer.yield(value) }
    }
  }

  /// The value now, then the latest one after each change, until `finish()`.
  func values() -> AsyncStream<Value> {
    let (values, observer) = AsyncStream<Value>.makeStream(bufferingPolicy: .bufferingNewest(1))
    let id: Int? = storage.withLock { storage in
      observer.yield(storage.value)
      guard !storage.isFinished else { return nil }
      storage.lastID += 1
      storage.observers[storage.lastID] = observer
      return storage.lastID
    }
    if let id {
      observer.onTermination = { [weak self] _ in self?.storage.withLock { $0.observers[id] = nil } }
    } else {
      observer.finish()
    }
    return values
  }

  func finish() {
    let observers = storage.withLock { storage in
      storage.isFinished = true
      return storage.observers
    }
    // Finishing calls `onTermination`, which takes the lock.
    for observer in observers.values { observer.finish() }
  }
}
