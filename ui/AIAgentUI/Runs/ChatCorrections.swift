//
//  ChatCorrections.swift
//  AIAgentUI
//
//  The owner's corrections to the running chat prompt (`prompt.steer`, runs protocol §2.11):
//  the composer sends one, the timeline shows it as a "You" node that follows its status
//  (Sent → Applied at step N) from `steer.status` events (§3.4).
//
//  A correction is kept with the run it was sent to (the timeline ledger), so its node stays
//  in that run after the next prompt starts. Statuses can arrive before `prompt.steer`'s
//  reply names the steer: they wait here until it does.
//

import Foundation

/// One correction the owner sent while a chat prompt ran.
struct TimelineCorrection: Identifiable, Equatable, Sendable {
    /// Local id, until and after the backend names the steer.
    let id: String
    var steerID: String?
    let text: String
    var how: SteerHow = .nextStep
    let sentAt: Date
    /// nil while sending.
    var status: SteerStatus?
    var step: Int?
    /// Why it wasn't sent (the reply's error), if it wasn't.
    var failure: String?

    init(id: String, steerID: String? = nil, text: String, how: SteerHow = .nextStep, sentAt: Date,
         status: SteerStatus?, step: Int?, failure: String? = nil) {
        self.id = id
        self.steerID = steerID
        self.text = text
        self.how = how
        self.sentAt = sentAt
        self.status = status
        self.step = step
        self.failure = failure
    }

    var statusLabel: String {
        if failure != nil { return ChatCorrections.Copy.notSent }
        switch status {
        case nil: return ChatCorrections.Copy.sending
        case .sent?: return how == .queue ? ChatCorrections.Copy.queued : ChatCorrections.Copy.sent
        case .queued?: return ChatCorrections.Copy.queued
        case .interrupted?: return ChatCorrections.Copy.interrupted
        case .applied?: return step.map { "Applied at step \($0)" } ?? ChatCorrections.Copy.applied
        case .dropped?: return ChatCorrections.Copy.dropped
        }
    }
}

/// `prompt.steer` (IPCClient conforms).
@MainActor
protocol PromptSteering: AnyObject {
    /// Returns the steer id.
    func steerPrompt(requestId: String, text: String, how: SteerHow) async throws -> String
}

@MainActor
final class ChatCorrections {
    static let shared = ChatCorrections()

    enum Copy {
        static let sending = "Sending"
        static let sent = "applies from the next step"
        static let queued = "Queued for after this answer"
        static let interrupted = "Interrupted the step · applies next"
        static let applied = "Applied"
        static let dropped = "Not applied: it had finished"
        static let notSent = "Not sent"
    }

    static let maxChars = 4_000
    private static let maxEarly = 64

    /// steer id → the correction's local id.
    private var bound: [String: String] = [:]
    /// Statuses that arrived before the reply named their steer.
    private var early: [String: (status: SteerStatus, step: Int?)] = [:]
    private var earlyOrder: [String] = []

    init() {}

    /// Sends `text` to the running prompt `requestID`. The "You" node shows at once
    /// ("Sending"); a failed send marks it "Not sent" and rethrows.
    func send(_ text: String, how: SteerHow, requestID: String, client: PromptSteering,
              recorder: TimelineRunRecorder, now: Date = Date()) async throws {
        let note = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !note.isEmpty, note.count <= Self.maxChars else { return }
        let localID = "you-" + UUID().uuidString
        recorder.noteCorrection(TimelineCorrection(id: localID, text: note, how: how, sentAt: now,
                                                   status: nil, step: nil))
        do {
            let steerID = try await client.steerPrompt(requestId: requestID, text: note, how: how)
            bound[steerID] = localID
            let known = early.removeValue(forKey: steerID)
            earlyOrder.removeAll { $0 == steerID }
            recorder.updateCorrection(localID) { correction in
                correction.steerID = steerID
                correction.status = known?.status ?? .sent
                correction.step = known?.step ?? correction.step
            }
        } catch {
            recorder.updateCorrection(localID) { $0.failure = error.localizedDescription }
            throw error
        }
    }

    /// Routes a `steer.status` system event. False for any other domain.
    @discardableResult
    func receive(_ event: IPCSystemEvent, recorder: TimelineRunRecorder) -> Bool {
        guard event.domain == "steer" else { return false }
        guard event.action == "status",
              let steerID = event.payload["steer_id"] as? String,
              let raw = event.payload["status"] as? String,
              let status = SteerStatus(rawValue: raw) else { return true }
        let step = (event.payload["step"] as? NSNumber)?.intValue
        guard let localID = bound[steerID] else {
            if early[steerID] == nil { earlyOrder.append(steerID) }
            early[steerID] = (status, step)
            while earlyOrder.count > Self.maxEarly { early.removeValue(forKey: earlyOrder.removeFirst()) }
            return true
        }
        recorder.updateCorrection(localID) { correction in
            correction.status = status
            if let step { correction.step = step }
        }
        return true
    }
}

#if os(macOS)
extension IPCClient: PromptSteering {
    func steerPrompt(requestId: String, text: String, how: SteerHow) async throws -> String {
        let content = try await sendRunRPC(method: "prompt.steer", params: [
            "request_id": AnyCodable(requestId), "text": AnyCodable(text), "how": AnyCodable(how.rawValue)])
        struct Reply: Decodable { let steer_id: String }
        guard let reply = try? JSONDecoder().decode(Reply.self, from: Data(content.utf8)) else {
            throw RunsClientError.malformedReply(method: "prompt.steer")
        }
        return reply.steer_id
    }
}
#endif
