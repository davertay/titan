import ClientProtocol
import DaemonStore
import Logging
import ServiceLifecycle

/// The subscriptions made on one client's connection.
struct ClientSubscriptions {
  let eventLog: EventLog
  let logger: Logger
  let send: ClientRequestHandler.Send

  private var tasks: [String: Task<Void, Never>] = [:]

  init(eventLog: EventLog, logger: Logger, send: @escaping ClientRequestHandler.Send) {
    self.eventLog = eventLog
    self.logger = logger
    self.send = send
  }

  /// Returns false, and starts nothing, if the connection already has a subscription with this ID.
  mutating func start(_ request: ClientRequest.Subscribe, in group: inout ThrowingDiscardingTaskGroup<any Error>) -> Bool {
    guard tasks[request.id] == nil else { return false }
    let task = Task { [self] in await follow(request) }
    tasks[request.id] = task
    group.addTask {
      await withTaskCancellationOrGracefulShutdownHandler {
        await task.value
      } onCancelOrGracefulShutdown: {
        task.cancel()
      }
    }
    return true
  }

  mutating func cancel(id: String) {
    tasks.removeValue(forKey: id)?.cancel()
  }

  private func follow(_ request: ClientRequest.Subscribe) async {
    do {
      try await eventLog.follow(from: request.position) { start in
        try await send(.subscribed(.init(id: request.id, start: start)))
      } onEvent: { event in
        try await send(.event(.init(id: request.id, event: event)))
      }
    } catch let error as EventLogError {
      logger.error("A subscription failed", metadata: ["reason": "\(error.localizedDescription)"])
      let message = "The daemon can't read its event log. The daemon's own log has the reason."
      try? await send(.error(.init(id: request.id, code: .subscriptionFailed, message: message)))
    } catch {
      // The subscription was cancelled, or sending failed because the connection is ending.
    }
  }
}
