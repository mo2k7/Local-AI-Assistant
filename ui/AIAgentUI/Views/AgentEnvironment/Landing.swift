import Foundation
import Observation
import SwiftUI

/// One change from the agent's VM edit that reached the owner's folder.
struct LandedChange: Equatable, Sendable, Identifiable {
    let root: String
    let relative: String
    let action: String
    let undoToken: String?
    var id: String { root + "/" + relative }
}

/// A file both the owner and the agent changed: kept as the owner's until they choose.
struct LandingConflict: Equatable, Sendable, Identifiable {
    let root: String
    let relative: String
    let clone: String
    var id: String { root + "/" + relative }
}

/// `shell.landed` (agent environment B5): what one VM edit run changed in the owner's folders.
struct LandingEvent: Equatable, Sendable, Identifiable {
    let runID: String
    let sessionID: String
    /// The prompt's request id (a Session 1 run's is "<run id>" or "<run id>.<n>").
    var requestID: String = ""
    let workspaceID: String
    let summary: String
    var landed: [LandedChange]
    let refused: [(root: String, relative: String, reason: String)]
    var conflicts: [LandingConflict]
    let more: Bool
    var id: String { runID }

    static func == (a: LandingEvent, b: LandingEvent) -> Bool {
        a.runID == b.runID && a.requestID == b.requestID && a.landed == b.landed && a.conflicts == b.conflicts && a.summary == b.summary
            && a.refused.map { "\($0.root)/\($0.relative)" } == b.refused.map { "\($0.root)/\($0.relative)" }
    }

    static func parse(_ payload: [String: Any]) -> LandingEvent? {
        guard let runID = payload["run_id"] as? String, !runID.isEmpty,
              let workspaceID = payload["workspace_id"] as? String, !workspaceID.isEmpty else { return nil }
        func strings(_ item: [String: Any], _ keys: String...) -> [String]? {
            let values = keys.compactMap { item[$0] as? String }
            return values.count == keys.count ? values : nil
        }
        let landed = (payload["landed"] as? [[String: Any]] ?? []).compactMap { item -> LandedChange? in
            guard let v = strings(item, "root", "relative", "action") else { return nil }
            let token = (item["undo_token"] as? String).flatMap { $0.hasPrefix("land-") ? $0 : nil }
            return LandedChange(root: v[0], relative: v[1], action: v[2], undoToken: token)
        }
        let refused = (payload["refused"] as? [[String: Any]] ?? []).compactMap { item -> (String, String, String)? in
            guard let v = strings(item, "root", "relative", "reason") else { return nil }
            return (v[0], v[1], v[2])
        }
        let conflicts = (payload["conflicts"] as? [[String: Any]] ?? []).compactMap { item -> LandingConflict? in
            guard let v = strings(item, "root", "relative", "clone") else { return nil }
            return LandingConflict(root: v[0], relative: v[1], clone: v[2])
        }
        return LandingEvent(runID: runID, sessionID: payload["session_id"] as? String ?? "",
                            requestID: payload["request_id"] as? String ?? "", workspaceID: workspaceID,
                            summary: payload["summary"] as? String ?? "", landed: landed,
                            refused: refused.map { (root: $0.0, relative: $0.1, reason: $0.2) },
                            conflicts: conflicts, more: payload["more"] as? Bool ?? false)
    }

    /// "3 changes landed" (what the row says).
    var headline: String {
        let n = landed.count
        var parts = ["\(n) change\(n == 1 ? "" : "s") landed"]
        if !conflicts.isEmpty { parts.append("\(conflicts.count) conflict\(conflicts.count == 1 ? "" : "s")") }
        if !refused.isEmpty { parts.append("\(refused.count) not landed") }
        return parts.joined(separator: " · ")
    }

    var undoTokens: [String] { landed.compactMap(\.undoToken) }
}

/// Sends the owner's landing controls (IPCClient in the app; a fake in tests).
@MainActor
protocol LandingTransport: AnyObject {
    func sendLandingRPC(method: String, params: [String: AnyCodable]) async throws -> String
}

extension IPCClient: LandingTransport {
    func sendLandingRPC(method: String, params: [String: AnyCodable]) async throws -> String {
        try await sendAgentEnvironmentRPC(method: method, params: params)
    }
}

/// The landings of each chat, newest last, with the owner's Undo and conflict answers.
@MainActor
@Observable
final class LandingStore {
    static let shared = LandingStore()
    static let keepPerSession = 20

    private(set) var events: [String: [LandingEvent]] = [:]
    var transport: (any LandingTransport)?

    /// The live connection when none was given (the app's IPC client).
    private var link: (any LandingTransport)? {
        transport ?? (ShellBridgeLink.ipc as? any LandingTransport)
    }

    init(transport: (any LandingTransport)? = nil) {
        self.transport = transport
    }

    /// `shell.landed` from AppState's event routing.
    func observe(_ event: IPCSystemEvent) {
        guard event.domain == "shell", event.action == "landed", let landing = LandingEvent.parse(event.payload)
        else { return }
        record(landing)
    }

    func record(_ landing: LandingEvent) {
        var list = events[landing.sessionID, default: []].filter { $0.runID != landing.runID }
        list.append(landing)
        events[landing.sessionID] = Array(list.suffix(Self.keepPerSession))
    }

    func landings(for sessionID: String) -> [LandingEvent] { events[sessionID] ?? [] }

    /// Every chat's landings that match (e.g. a run's, by `requestID`), oldest first per chat.
    func landings(where matches: (LandingEvent) -> Bool) -> [LandingEvent] {
        events.keys.sorted().flatMap { (events[$0] ?? []).filter(matches) }
    }

    /// Undoes every change of one landing (newest first, the order they reverse cleanly).
    func undo(_ landing: LandingEvent) async throws {
        guard let transport = link else { throw AccessModesModel.Failure.refused("not connected") }
        for token in landing.undoTokens.reversed() {
            _ = try await transport.sendLandingRPC(method: "shell.landing_undo", params: ["token": AnyCodable(token)])
        }
        update(landing.runID, sessionID: landing.sessionID) { $0.landed = [] }
    }

    /// Keep Yours (`keepYours`) or Take Agent's for one conflict.
    func resolve(_ conflict: LandingConflict, in landing: LandingEvent, keepYours: Bool) async throws {
        guard let transport = link else { throw AccessModesModel.Failure.refused("not connected") }
        _ = try await transport.sendLandingRPC(method: "shell.conflict_resolve", params: [
            "workspace_id": AnyCodable(landing.workspaceID), "root": AnyCodable(conflict.root),
            "relative": AnyCodable(conflict.relative), "clone": AnyCodable(conflict.clone),
            "keep": AnyCodable(keepYours ? "yours" : "agent"),
        ])
        update(landing.runID, sessionID: landing.sessionID) { $0.conflicts.removeAll { $0.id == conflict.id } }
    }

    private func update(_ runID: String, sessionID: String, _ change: (inout LandingEvent) -> Void) {
        guard var list = events[sessionID], let index = list.firstIndex(where: { $0.runID == runID }) else { return }
        change(&list[index])
        events[sessionID] = list
    }
}

// MARK: - Views

/// "N changes landed · View Changes · Undo" under a VM edit (plan B5).
struct LandingUndoRow: View {
    let event: LandingEvent
    let onUndo: () async -> Void
    @State private var expanded = false
    @State private var working = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Icon(.check, size: 12).foregroundStyle(Theme.fg2)
                Text(event.headline)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.fg1)
                Spacer(minLength: 8)
                Button(expanded ? "Hide Changes" : "View Changes") { expanded.toggle() }
                    .buttonStyle(.borderless)
                    .font(.system(size: 12))
                if !event.undoTokens.isEmpty {
                    Button("Undo") {
                        working = true
                        Task {
                            await onUndo()
                            working = false
                        }
                    }
                    .buttonStyle(.borderless)
                    .font(.system(size: 12, weight: .semibold))
                    .disabled(working)
                    .accessibilityHint("Puts back every file this command changed")
                }
            }
            if expanded {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(event.landed) { change in
                        Text("\(change.action.capitalized) \(change.relative)")
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(Theme.fg2)
                    }
                    ForEach(Array(event.refused.enumerated()), id: \.offset) { _, item in
                        Text("Not landed: \(item.relative) — \(item.reason)")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Theme.fg2)
                    }
                }
                .padding(.leading, 20)
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .contain)
    }
}

/// A conflict: the owner changed the file too. Keep Yours / Take Agent's, equal weight;
/// Esc keeps the owner's (plan B5).
struct ConflictCard: View {
    let conflict: LandingConflict
    let onResolve: (_ keepYours: Bool) async -> Void
    @State private var working = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Icon(.warn, size: 13).foregroundStyle(Theme.warning)
                Text("You and the agent both changed \(conflict.relative)")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Theme.fg1)
            }
            Text("Your version is kept until you choose.")
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.fg2)
            HStack(spacing: 8) {
                Button("Keep Yours") { answer(true) }
                    .keyboardShortcut(.cancelAction)
                    .frame(maxWidth: .infinity)
                Button("Take Agent’s") { answer(false) }
                    .frame(maxWidth: .infinity)
            }
            .disabled(working)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.cardBackground))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.glassStroke, lineWidth: 0.5))
    }

    private func answer(_ keepYours: Bool) {
        working = true
        Task {
            await onResolve(keepYours)
            working = false
        }
    }
}

/// The chat's landings with their controls (the legacy timeline shows this at the end).
struct LandingsSection: View {
    let sessionID: String
    var store: LandingStore = .shared

    var body: some View {
        let landings = store.landings(for: sessionID)
        if !landings.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(landings) { landing in
                    if !landing.landed.isEmpty || !landing.refused.isEmpty {
                        LandingUndoRow(event: landing) { try? await store.undo(landing) }
                    }
                    ForEach(landing.conflicts) { conflict in
                        ConflictCard(conflict: conflict) { keepYours in
                            try? await store.resolve(conflict, in: landing, keepYours: keepYours)
                        }
                    }
                }
            }
        }
    }
}
