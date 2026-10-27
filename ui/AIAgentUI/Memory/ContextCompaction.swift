//
//  ContextCompaction.swift
//  AIAgentUI
//
//  Session 7: compaction the owner can see and trigger (docs/memory-architecture/protocol.md).
//  - The backend sends `context.compacted` when a long task stored finished tool results to
//    stay light; the timeline shows a plain-words marker (they can be read back).
//  - Compact Now (`/compact`, the palette): a running task stores its finished results at its
//    next step; an idle chat starts a fresh context window from its next message. Nothing is
//    deleted either way.
//

import Foundation

enum ContextCompactionCopy {
    static let compactNow = "Compact Now"
    static let slashSub = "Free up room: store finished results, start a fresh context"
    static let paletteDetail =
        "A long task stores the results it has finished with (it can read them back) and keeps going. An idle chat starts a fresh context from your next message; earlier messages stay in the chat."
    static let runningSub = "Stores this task's finished results at its next step"
    static let chatSub = "Starts a fresh context from your next message"
    static let notSent = "Compact Now not sent"
    static let verb = "Compact"
    static let keywords = "compact compaction context room memory light fresh"

    /// Compact Now stored nothing: why, by the backend's reason code (`context.compact_skipped`).
    /// An unknown code shows nothing rather than text from the wire.
    static func skipped(reason: String) -> String? {
        switch reason {
        case "nothing_finished": return "Nothing to compact yet: this task has no finished results to store."
        case "kept_original": return "Kept everything: the compacted version couldn't be checked, so nothing was stored."
        case "temporary_chat": return "Nothing compacted: this is a temporary chat, so nothing is stored."
        case "turned_off": return "Nothing compacted: compaction is turned off."
        default: return nil
        }
    }

    /// The timeline marker for an automatic or requested compaction.
    static func compacted(count: Int, forced: Bool) -> String {
        let what = count == 1 ? "1 finished result" : "\(count) finished results"
        return (forced ? "Compacted as you asked: stored " : "Stored ")
            + what + " to keep this task light. The agent can read them back."
    }
}

/// What `context.compact` answers.
struct ContextCompactReply: Decodable, Equatable, Sendable {
    let scheduled: Bool
    let place: String
    let note: String

    enum CodingKeys: String, CodingKey {
        case scheduled, note
        case place = "where"
    }
}

@MainActor
protocol ContextCompacting: AnyObject {
    func compactContext(requestId: String?, sessionId: String?) async throws -> ContextCompactReply
}

#if os(macOS)
extension IPCClient: ContextCompacting {
    func compactContext(requestId: String?, sessionId: String?) async throws -> ContextCompactReply {
        var params: [String: AnyCodable] = [:]
        if let requestId { params["request_id"] = AnyCodable(requestId) }
        if let sessionId { params["session_id"] = AnyCodable(sessionId) }
        let content = try await sendRunRPC(method: "context.compact", params: params)
        guard let reply = try? JSONDecoder().decode(ContextCompactReply.self,
                                                    from: Data(content.utf8)) else {
            throw RunsClientError.malformedReply(method: "context.compact")
        }
        return reply
    }
}
#endif

/// Compact Now: the running prompt if there is one, else the chat. Calls back with whether
/// the backend took it and the plain-words note to show.
@MainActor
enum ContextCompactNow {
    static func run(client: ContextCompacting, runningRequestID: String?, sessionID: String,
                    done: @escaping @MainActor (Bool, String) -> Void) {
        Task { @MainActor in
            do {
                let reply = try await client.compactContext(
                    requestId: runningRequestID,
                    sessionId: runningRequestID == nil && !sessionID.isEmpty ? sessionID : nil)
                done(reply.scheduled, reply.note)
            } catch IPCRequestError.refused(let reason, let message, _)
                        where ["not_found", "store_unavailable", "capability_missing",
                               "not_in_flight"].contains(reason) && !message.isEmpty {
                // The handler's own words ("That chat has nothing to compact yet.",
                // "Compaction is turned off right now.", "That task isn't running right now.").
                done(false, TimelineFormat.display(message, limit: 160))
            } catch {
                done(false, ContextCompactionCopy.notSent)
            }
        }
    }
}

/// Routes `context`-domain system events into the chat timeline (synchronously, beside the
/// corrections router). False for any other domain.
@MainActor
final class ContextEvents {
    static let shared = ContextEvents()

    /// Where a prompt's note goes (Session 6's parallel chats): the same answer as for its pause
    /// notes, so a chat answering off screen gets its own marker, never the one on screen's.
    var place: @MainActor (String) -> ChatPause.NotePlace = { ChatPause.shared.place($0) }

    @discardableResult
    func receive(_ event: IPCSystemEvent, recorder: TimelineRunRecorder) -> Bool {
        guard event.domain == "context" else { return false }
        switch event.action {
        case "compacted":
            let count = (event.payload["archived"] as? NSNumber)?.intValue ?? 0
            guard count > 0 else { return true }
            let forced = (event.payload["forced"] as? NSNumber)?.boolValue ?? false
            note(TimelineContextNote(text: ContextCompactionCopy.compacted(count: count, forced: forced),
                                     at: Date()), event.requestID, recorder)
        case "compact_skipped":
            guard let reason = event.payload["reason"] as? String,
                  let text = ContextCompactionCopy.skipped(reason: reason) else { return true }
            note(TimelineContextNote(text: text, at: Date(), stored: false), event.requestID, recorder)
        default:
            break
        }
        return true
    }

    private func note(_ note: TimelineContextNote, _ requestID: String?, _ recorder: TimelineRunRecorder) {
        switch requestID.map(place) ?? .live {
        case .live: recorder.noteContext(note)
        case .row(let row): recorder.noteContext(note, rowID: row)
        case .nowhere: break
        }
    }
}
