//
//  SteeringComposerView.swift
//  AIAgentUI
//
//  Session 4 (Steering pick A: the composer becomes the steer box). With no target it
//  starts a new run in the workspace. Once the owner clicks an agent (or presses ⌘1–9) it
//  turns into that agent's steer box: blue ring, "Steer “<task>”", the live step and three
//  labelled buttons — Steer at Next Step ⏎, Queue After Turn ⌥⏎, Interrupt ⌘. — plus Pin as
//  Rule and Let Go (esc). A finished target turns the note into a follow-up run.
//  Hold the mic (or fn while the pointer is over the field) to talk; words land in the field.
//

import SwiftUI

/// Which composer buttons show and work, from the controller's state alone.
struct ComposerButtons: Equatable {
    enum Mode: Equatable {
        case newRun, steer, followUp

        var primaryTitle: String {
            switch self {
            case .newRun: return "Start Run"
            case .steer: return "Steer at Next Step"
            case .followUp: return "Start Follow-Up"
            }
        }
    }

    var mode: Mode
    var primaryEnabled: Bool
    var queueEnabled: Bool
    var interruptEnabled: Bool
    var pinEnabled: Bool

    @MainActor
    static func of(_ controller: SteeringController) -> ComposerButtons {
        let mode: Mode = controller.target.map { $0.isLive ? .steer : .followUp } ?? .newRun
        let steering = mode == .steer
        return ComposerButtons(mode: mode,
                               primaryEnabled: controller.canSend,
                               queueEnabled: steering && controller.canSend,
                               interruptEnabled: steering && controller.canInterrupt,
                               pinEnabled: steering && controller.canSend)
    }
}

struct SteeringComposerView: View {
    @Bindable var controller: SteeringController
    let onOptions: () -> Void

    @Environment(\.staticSnapshotRendering) private var staticRendering
    @ReducedMotion private var reduceMotion
    @StateObject private var voice = ComposerVoice()
    @State private var hovering = false
    @FocusState private var focused: Bool

    var body: some View {
        let buttons = ComposerButtons.of(controller)
        VStack(alignment: .leading, spacing: 0) {
            if let target = controller.target {
                header(target)
                    .transition(.opacity)
            }
            field
            if voice.isTalking, !voice.partial.isEmpty {
                Text(verbatim: voice.partial)
                    .font(Theme.Fonts.secondaryBody)
                    .foregroundStyle(Theme.fg2)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 4)
            }
            actions(buttons)
            if let error = controller.lastError {
                Text(verbatim: error)
                    .font(Theme.Fonts.caption)
                    .foregroundStyle(Theme.danger)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
            }
        }
        .background(Theme.inputBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.card))
        .overlay {
            RoundedRectangle(cornerRadius: Theme.Radius.card)
                .strokeBorder(buttons.mode == .steer ? Theme.accent : Theme.depthFloatingStroke,
                              lineWidth: buttons.mode == .steer ? 2 : Theme.Size.hairline)
        }
        .shadow(color: buttons.mode == .steer ? Theme.focusRing : Theme.clear, radius: 4)
        .animation(WorkspaceMotion.chip(reduceMotion: reduceMotion), value: buttons.mode)
        .onHover { hovering = $0 }
        .onAppear(perform: startVoice)
        .onDisappear { voice.stopFnMonitor() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(controller.target == nil ? Text("New Run") : Text(verbatim: controller.headerTitle))
    }

    private func header(_ target: SteerTargetInfo) -> some View {
        HStack(spacing: 7) {
            Image(systemName: target.isLive ? "steeringwheel" : "arrow.uturn.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.accent)
            Text(verbatim: controller.headerTitle)
                .font(Theme.Fonts.rowTitle)
                .foregroundStyle(Theme.accent)
                .lineLimit(1)
                .truncationMode(.middle)
            WorkspaceChip(target.stepLabel, color: Theme.fg2)
            Spacer(minLength: 8)
            Button(action: controller.letGo) {
                HStack(spacing: 5) {
                    Text("Let Go")
                    KeyHint(text: "esc")
                }
            }
            .buttonStyle(WorkspaceButtonStyle(fill: false))
            .help("Stop steering this agent (esc)")
        }
        .padding(.horizontal, 12)
        .padding(.top, 9)
    }

    @ViewBuilder private var field: some View {
        HStack(alignment: .bottom, spacing: 8) {
            if controller.target == nil {
                Image(systemName: "plus")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.fg3)
                    .padding(.bottom, 2)
            }
            if staticRendering {
                Text(verbatim: controller.draft.isEmpty ? controller.placeholder : controller.draft)
                    .font(Theme.Fonts.body)
                    .foregroundStyle(controller.draft.isEmpty ? Theme.fg3 : Theme.fg1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                TextField(controller.placeholder, text: $controller.draft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(Theme.Fonts.body)
                    .foregroundStyle(Theme.fg1)
                    .lineLimit(1...6)
                    .focused($focused)
                    .onKeyPress(.return, phases: .down) { press in
                        guard !press.modifiers.contains(.shift) else { return .ignored }
                        let modifiers: SteerModifiers = press.modifiers.contains(.option) ? .option : []
                        Task { await controller.handle(.returnKey, modifiers: modifiers) }
                        return .handled
                    }
                    .onKeyPress(characters: ["."], phases: .down) { press in
                        guard press.modifiers.contains(.command), controller.target?.isLive == true else { return .ignored }
                        Task { await controller.handle(.period, modifiers: .command) }
                        return .handled
                    }
                    .onKeyPress(.escape) {
                        guard controller.target != nil else { return .ignored }
                        controller.letGo()
                        return .handled
                    }
                    .accessibilityLabel(Text(verbatim: controller.placeholder))
            }
            micButton
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private var micButton: some View {
        Image(systemName: voice.isTalking ? "mic.fill" : "mic")
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(voice.isTalking ? Theme.accent : Theme.fg2)
            .frame(width: 26, height: 26)
            .background(voice.isTalking ? Theme.hoverBackground : Theme.clear, in: Circle())
            .contentShape(Circle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { _ in if !voice.isTalking { voice.begin(fromKey: false) } }
                .onEnded { _ in voice.end() })
            .help("Hold to talk, or hold fn")
            .accessibilityLabel("Hold to Talk")
            .accessibilityAddTraits(.isButton)
    }

    @ViewBuilder private func actions(_ buttons: ComposerButtons) -> some View {
        Group {
            switch buttons.mode {
            case .newRun:
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                        options
                        Spacer(minLength: 8)
                        Text("⏎ Start Run · click an agent to steer it")
                            .font(Theme.Fonts.caption)
                            .foregroundStyle(Theme.fg3)
                        primary(buttons, symbol: "arrow.up", hint: "⏎")
                    }
                    ChipFlow(spacing: 6) {
                        options
                        primary(buttons, symbol: "arrow.up", hint: "⏎")
                    }
                }
            case .steer:
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                        steerActions(buttons)
                        Spacer(minLength: 8)
                        pin(buttons)
                    }
                    ChipFlow(spacing: 6) {
                        steerActions(buttons)
                        pin(buttons)
                    }
                }
            case .followUp:
                primary(buttons, symbol: "arrow.uturn.right", hint: "⏎")
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 9)
    }

    private var options: some View {
        Button("Options…", action: onOptions)
            .buttonStyle(WorkspaceButtonStyle(fill: false))
            .help("Skills, budget and mode for the new run")
    }

    @ViewBuilder private func steerActions(_ buttons: ComposerButtons) -> some View {
        primary(buttons, symbol: "arrow.right", hint: "⏎")
        Button { Task { await controller.handle(.returnKey, modifiers: .option) } } label: {
            Label { HStack(spacing: 5) { Text("Queue After Turn"); KeyHint(text: "⌥⏎") } } icon: { Image(systemName: "clock") }
        }
        .buttonStyle(WorkspaceButtonStyle(fill: false))
        .disabled(!buttons.queueEnabled)
        .help("Hold the note until the agent finishes this turn")
        Button { Task { await controller.handle(.period, modifiers: .command) } } label: {
            Label { HStack(spacing: 5) { Text("Interrupt"); KeyHint(text: "⌘.") } } icon: { Image(systemName: "bolt") }
        }
        .buttonStyle(WorkspaceButtonStyle(fill: false))
        .disabled(!buttons.interruptEnabled)
        .help("Stop the current step now, then apply the note")
    }

    private func pin(_ buttons: ComposerButtons) -> some View {
        Button { Task { await controller.pinDraftAsRule() } } label: { Label("Pin as Rule", systemImage: "pin") }
            .buttonStyle(WorkspaceButtonStyle(fill: false))
            .disabled(!buttons.pinEnabled)
            .help("Keep this as a rule for the rest of the run")
    }

    private func primary(_ buttons: ComposerButtons, symbol: String, hint: String) -> some View {
        Button { Task { await controller.handle(.returnKey) } } label: {
            Label { HStack(spacing: 5) { Text(buttons.mode.primaryTitle); Text(verbatim: hint).opacity(0.8) } }
                icon: { Image(systemName: symbol) }
        }
        .buttonStyle(WorkspaceButtonStyle(kind: .accent, fill: false))
        .disabled(!buttons.primaryEnabled)
    }

    private func startVoice() {
        guard !staticRendering else { return }
        voice.onFinal = { [controller] words in
            let trimmed = words.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            controller.draft += (controller.draft.isEmpty ? "" : " ") + trimmed
        }
        voice.startFnMonitor(isArmed: { hovering || focused })
    }
}
