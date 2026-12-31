import HummingbirdCore
import Logging
import NIOCore
import NIOHTTP1

/// Closes connections that haven't sent a request when the server shuts down.
/// Hummingbird only handles them after the first request, so one would otherwise block shutdown forever.
struct PromptShutdownChannel<Base: ServerChildChannel>: ServerChildChannel {
  let base: Base

  func setup(channel: any Channel, logger: Logger) -> EventLoopFuture<Base.Value> {
    base.setup(channel: channel, logger: logger)
      .flatMapThrowing { value in
        try channel.pipeline.syncOperations.addHandler(AwaitingRequestHandler())
        return value
      }
  }

  func handle(value: Base.Value, logger: Logger) async {
    await base.handle(value: value, logger: logger)
  }
}

private final class AwaitingRequestHandler: ChannelInboundHandler {
  typealias InboundIn = NIOAny

  private var isAwaitingRequest = true

  func channelRead(context: ChannelHandlerContext, data: NIOAny) {
    isAwaitingRequest = false
    context.fireChannelRead(data)
  }

  func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
    if event is HTTPServerUpgradeEvents {
      isAwaitingRequest = false
    } else if event is ChannelShouldQuiesceEvent, isAwaitingRequest {
      context.close(promise: nil)
    }
    context.fireUserInboundEventTriggered(event)
  }
}
