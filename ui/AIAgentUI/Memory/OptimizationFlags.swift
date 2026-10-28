//
//  OptimizationFlags.swift
//  AIAgentUI
//
//  Session 7 (M10 rollout, spec §25): Settings › Model › Speed and Cost. Each optimization the
//  backend has, in plain words, with a switch. Turning one on or off never changes a permission
//  (protocol §2, `arch.flags` / `arch.flags_set`). One that isn't built yet, or that the
//  launch turned off, says so and can't be switched; one that stopped after a failure says why.
//

import SwiftUI

struct OptimizationFlag: Decodable, Identifiable, Equatable, Sendable {
    let name: String
    let label: String
    let why: String
    let enabled: Bool
    let available: Bool
    let forcedOff: Bool
    let stoppedReason: String

    var id: String { name }

    enum CodingKeys: String, CodingKey {
        case name, label, why, enabled, available
        case forcedOff = "forced_off"
        case stoppedReason = "stopped_reason"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        label = try c.decode(String.self, forKey: .label)
        why = try c.decode(String.self, forKey: .why)
        enabled = try c.decode(Bool.self, forKey: .enabled)
        available = try c.decodeIfPresent(Bool.self, forKey: .available) ?? true
        forcedOff = try c.decode(Bool.self, forKey: .forcedOff)
        stoppedReason = try c.decode(String.self, forKey: .stoppedReason)
    }

    /// Whether the switch can be moved.
    var canSwitch: Bool { available && !forcedOff }

    /// What the row says under the label.
    var detail: String {
        if forcedOff { return OptimizationCopy.forcedOff }
        if !stoppedReason.isEmpty { return OptimizationCopy.stopped }
        return why
    }
}

enum OptimizationCopy {
    static let group = "Speed and Cost"
    static let footnote = "These change how much each task costs and how quickly it runs, never what it's allowed to do."
    static let forcedOff = "Turned off when the app started. It can't be switched on until the next start."
    static let stopped = "Stopped after a problem in this session; work goes on the ordinary way. Switch it on to try again."
    static let failed = "Couldn't change that setting. Try again."
}

@MainActor
protocol OptimizationClient: AnyObject {
    func optimizationRPC(_ method: String, _ params: [String: AnyCodable]) async throws -> String
}

#if os(macOS)
extension IPCClient: OptimizationClient {
    func optimizationRPC(_ method: String, _ params: [String: AnyCodable]) async throws -> String {
        try await sendRunRPC(method: method, params: params)
    }
}
#endif

@MainActor
@Observable
final class OptimizationFlagsModel {
    private(set) var flags: [OptimizationFlag] = []
    private(set) var loaded = false
    private(set) var message: String?
    private let client: OptimizationClient?

    init(client: OptimizationClient?) { self.client = client }

    func load() async {
        guard let client else { return }
        guard let flags = try? await decode(client.optimizationRPC("arch.flags", [:])) else { return }
        self.flags = flags
        loaded = true
    }

    func set(_ flag: OptimizationFlag, on: Bool) async {
        guard flag.canSwitch, flag.enabled != on, let client else { return }
        do {
            flags = try decode(await client.optimizationRPC(
                "arch.flags_set", ["name": AnyCodable(flag.name), "enabled": AnyCodable(on)]))
            message = nil
        } catch {
            message = OptimizationCopy.failed
        }
    }

    private func decode(_ content: String) throws -> [OptimizationFlag] {
        struct Reply: Decodable { let flags: [OptimizationFlag] }
        return try JSONDecoder().decode(Reply.self, from: Data(content.utf8)).flags
    }
}

/// The Settings › Model group.
struct OptimizationsGroup: View {
    @State private var model: OptimizationFlagsModel

    init(client: OptimizationClient?) {
        _model = State(initialValue: OptimizationFlagsModel(client: client))
    }

    var body: some View {
        SettingsGroup(title: OptimizationCopy.group, note: OptimizationCopy.footnote) {
            ForEach(Array(model.flags.enumerated()), id: \.element.id) { index, flag in
                if index > 0 { SettingsRowDivider() }
                SettingsFormRow(label: flag.label, sub: flag.detail) {
                    Toggle(flag.label, isOn: Binding(
                        get: { flag.enabled },
                        set: { on in Task { await model.set(flag, on: on) } }))
                        .labelsHidden()
                        .disabled(!flag.canSwitch)
                        .accessibilityIdentifier("settings.optimization.\(flag.name)")
                }
            }
            if let message = model.message {
                Text(message).font(Theme.Fonts.footnote).foregroundStyle(Theme.danger)
            }
        }
        .task { await model.load() }
    }
}

#if DEBUG
@MainActor
private final class PreviewOptimizations: OptimizationClient {
    func optimizationRPC(_ method: String, _ params: [String: AnyCodable]) async throws -> String {
        #"{"flags":[{"name":"structured_context","label":"Organized context","why":"Keeps your words whole and puts stable parts first so repeats cost less.","enabled":true,"default":true,"set":true,"available":true,"forced_off":false,"stopped_reason":""},{"name":"semantic_reuse","label":"Reuse earlier decisions on unchanged data","why":"Off until it has been measured on real tasks.","enabled":false,"default":false,"set":false,"available":true,"forced_off":false,"stopped_reason":""},{"name":"prefix_scheduling","label":"Send similar requests together","why":"This optimization isn't built yet.","enabled":false,"default":false,"set":false,"available":false,"forced_off":false,"stopped_reason":""}]}"#
    }
}

#Preview("Speed and Cost · light") {
    OptimizationsGroup(client: PreviewOptimizations()).padding().redesignPreviewCanvas()
        .preferredColorScheme(.light)
}

#Preview("Speed and Cost · dark") {
    OptimizationsGroup(client: PreviewOptimizations()).padding().redesignPreviewCanvas()
        .preferredColorScheme(.dark)
}

#Preview("Speed and Cost · Reduce Motion") {
    OptimizationsGroup(client: PreviewOptimizations()).padding().redesignPreviewCanvas()
        .forceReducedMotion()
}
#endif
