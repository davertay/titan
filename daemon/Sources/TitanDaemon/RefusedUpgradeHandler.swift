import Hummingbird
import NIOCore
import NIOHTTP1

/// Sets the status of a refused WebSocket upgrade, which Hummingbird always answers with a 400.
final class RefusedUpgradeHandler: ChannelOutboundHandler {
  typealias OutboundIn = HTTPServerResponsePart
  typealias OutboundOut = HTTPServerResponsePart

  private let status: HTTPResponseStatus

  private init(status: HTTPResponseStatus) {
    self.status = status
  }

  static func install(on channel: any Channel, status: HTTPResponse.Status) async throws {
    try await channel.eventLoop
      .submit {
        let handler = RefusedUpgradeHandler(status: HTTPResponseStatus(statusCode: status.code))
        try channel.pipeline.syncOperations.addHandler(handler)
      }
      .get()
  }

  func write(context: ChannelHandlerContext, data: NIOAny, promise: EventLoopPromise<Void>?) {
    guard case .head(var head) = unwrapOutboundIn(data) else {
      context.write(data, promise: promise)
      return
    }
    head.status = status
    context.write(wrapOutboundOut(.head(head)), promise: promise)
  }
}
