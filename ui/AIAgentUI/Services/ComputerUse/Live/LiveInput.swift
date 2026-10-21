#if os(macOS)
import Foundation

/// Shared marker for input the agent itself posts (Ruling 18). The executor
/// stamps every synthetic CGEvent's `eventSourceUserData` with this tag; the
/// owner-input monitor and the live overlay use it to tell the agent's events
/// from the owner's. Defined only here.
enum LiveInput {
    static let syntheticTag: Int64 = 0xA1A6E417
}
#endif
