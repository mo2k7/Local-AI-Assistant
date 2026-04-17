//
//  SiriSimulatorView.swift
//  AIAgentUI — Debug Siri Simulator (Wave 3b Agent L)
//
//  Top-level SwiftUI view for the Debug Siri Simulator.  DEBUG-only —
//  the file is compiled out of Release builds.
//
//  Access path: Main app → Settings → tap version string 7 times →
//  "Debug Siri Simulator" entry unlocked (wired in Wave 5 §9.10).
//
//  See `docs/superpowers/specs/2026-04-16-siri-intents-design.md` §9.2.
//

#if DEBUG
import SwiftUI
import AIAgentCore

/// Top-level Debug Siri Simulator surface.  Layout (per §9.2):
///
/// 1. Intent controls (picker + query textbox)
/// 2. Timing controls (clock mode + LLM delay + escalation toggle)
/// 3. Permission mode (auto/deny/interactive)
/// 4. Handoff toggle
/// 5. Action buttons (Fire / Cancel / Replay)
/// 6. Live snippet preview (pixel-identical SiriAgentView) — wired in
///    Wave 5 once Agent K's `SiriAgentView` lands
/// 7. Event log
/// 8. Recording controls
/// 9. Replay controls
@available(iOS 17.0, macOS 14.0, *)
public struct SiriSimulatorView: View {

    // MARK: State

    @State private var controller: SiriSimulatorController

    // MARK: Init

    public init(controller: SiriSimulatorController = SiriSimulatorController()) {
        self._controller = State(initialValue: controller)
    }

    // MARK: Body

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                intentControls
                timingControls
                permissionControls
                handoffToggle
                actionButtons
                snippetPreviewPlaceholder
                eventLog
                recordingControls
                replayControls
            }
            .padding()
            .accessibilityIdentifier("simulator.root")
        }
        .navigationTitle("Siri Simulator — DEBUG")
    }

    // MARK: Sub-views

    /// Intent picker + query editor.
    private var intentControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Intent").font(.caption).foregroundStyle(.secondary)
            TextField("Intent identifier", text: $controller.selectedIntent)
                .textFieldStyle(.roundedBorder)
            TextField("Query", text: $controller.query)
                .textFieldStyle(.roundedBorder)
        }
    }

    /// Timing controls — clock mode, LLM delay, escalation toggle.
    private var timingControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle("Simulated clock", isOn: $controller.simulatedClockEnabled)
                .accessibilityIdentifier("simulator.simulatedClockToggle")
            HStack {
                Text("LLM delay")
                Slider(value: $controller.llmDelay, in: 0...30)
                    .accessibilityIdentifier("simulator.llmDelaySlider")
                Text("\(controller.llmDelay, specifier: "%.1f")s")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Toggle("Escalate at T=8s", isOn: $controller.escalationEnabled)
                .accessibilityIdentifier("simulator.escalationToggle")
        }
    }

    /// Permission mode picker.
    private var permissionControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Permissions").font(.caption).foregroundStyle(.secondary)
            Picker("Permission mode", selection: $controller.permissionMode) {
                ForEach(SiriSimulatorController.PermissionMode.allCases, id: \.self) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("simulator.permissionModePicker")
        }
    }

    /// Simulate handoff toggle.
    private var handoffToggle: some View {
        Toggle("Simulate handoff at T=8s", isOn: $controller.simulateHandoff)
    }

    /// Fire / Cancel buttons.
    private var actionButtons: some View {
        HStack {
            Button("Fire") { Task { await controller.fire() } }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("simulator.fireButton")
            Button("Cancel") { Task { await controller.cancel() } }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("simulator.cancelButton")
        }
    }

    /// Placeholder for the snippet preview — wired to
    /// `SiriAgentView` in Wave 5 once it lands from Agent K.
    private var snippetPreviewPlaceholder: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Snippet preview").font(.caption).foregroundStyle(.secondary)
            RoundedRectangle(cornerRadius: 12)
                .fill(.gray.opacity(0.2))
                .frame(height: 200)
                .overlay {
                    Text("SiriAgentView — preview wired in Wave 5")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
        }
        .accessibilityIdentifier("simulator.snippetPreview")
    }

    /// Scrollable event log.
    private var eventLog: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Event log").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Clear") { controller.clearLog() }
                    .font(.caption)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(controller.eventLog.enumerated()), id: \.offset) { _, line in
                        Text(line).font(.system(.footnote, design: .monospaced))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 180)
            .padding(6)
            .background(.gray.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
            .accessibilityIdentifier("simulator.eventLog")
        }
    }

    /// Start / stop recording controls.
    private var recordingControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Recording").font(.caption).foregroundStyle(.secondary)
            HStack {
                Button(controller.isRecording ? "Stop recording" : "Start recording") {
                    if controller.isRecording {
                        Task { _ = await controller.stopRecording() }
                    } else {
                        controller.startRecording(name: "custom_\(Int(Date().timeIntervalSince1970))")
                    }
                }
                .buttonStyle(.bordered)
            }
        }
    }

    /// Fixture selector + replay button.
    private var replayControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Replay fixture").font(.caption).foregroundStyle(.secondary)
            Picker("Fixture", selection: $controller.selectedFixture) {
                Text("(none)").tag(FixtureName?.none)
                ForEach(FixtureName.allCases, id: \.self) { name in
                    Text(name.rawValue).tag(FixtureName?.some(name))
                }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("simulator.fixturePicker")
            Button("Replay selected") {
                guard let name = controller.selectedFixture else { return }
                Task { await controller.replay(name) }
            }
            .buttonStyle(.bordered)
            .disabled(controller.selectedFixture == nil)
            .accessibilityIdentifier("simulator.replayButton")
        }
    }
}
#endif
