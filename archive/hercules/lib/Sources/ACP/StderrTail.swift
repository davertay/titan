import Foundation
import Synchronization

/// The last few kilobytes an agent wrote to stderr, kept so a failure can show what the agent said
/// before it went wrong. Filled by ``AgentProcess`` while the agent runs; complete once
/// ``AgentProcess/withConnection(handlingRequests:handlingNotifications:stderr:_:)`` has returned.
public final class StderrTail: Sendable {
    /// How many trailing bytes are kept.
    public let limit: Int
    private let buffer = Mutex(Data())

    public init(limit: Int = 16384) {
        self.limit = limit
    }

    func append(_ bytes: UnsafeRawBufferPointer) {
        buffer.withLock { buffer in
            buffer.append(contentsOf: bytes)
            if buffer.count > limit {
                buffer.removeFirst(buffer.count - limit)
            }
        }
    }

    /// The kept bytes as text. A multi-byte character cut in half by the limit decodes as `�`.
    public var text: String {
        buffer.withLock { String(decoding: $0, as: UTF8.self) }
    }
}
