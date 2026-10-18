#if os(macOS)
import CoreGraphics
import Foundation

/// Where the pointer is and how to put it back. A seam so tests never move
/// the real cursor.
protocol CursorControlling: Sendable {
    /// Current pointer position, global points, top-left origin.
    func location() -> CGPoint
    /// Moves the pointer without generating a mouse event.
    func warp(to point: CGPoint)
}

struct SystemCursor: CursorControlling {
    func location() -> CGPoint {
        // CGEvent locations are top-left global (NSEvent.mouseLocation is not).
        CGEvent(source: nil)?.location ?? .zero
    }

    func warp(to point: CGPoint) {
        CGWarpMouseCursorPosition(point)
        // Re-couple the mouse and cursor after the warp (it decouples briefly).
        CGAssociateMouseAndMouseCursorPosition(1)
    }
}

/// Saves the owner's pointer position before synthetic mouse input and puts
/// it back afterwards, on every path (error paths included).
struct CursorRestorer {
    let cursor: any CursorControlling

    func preserving<T>(_ body: () throws -> T) rethrows -> T {
        let saved = cursor.location()
        defer { cursor.warp(to: saved) }
        return try body()
    }
}
#endif
