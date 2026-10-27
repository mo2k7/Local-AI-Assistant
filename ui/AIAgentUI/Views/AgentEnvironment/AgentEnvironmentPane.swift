#if os(macOS)
import Observation
import SwiftUI

/// Settings › Agent Environment (plan D3 and G1): the Full Access helper, and the agent's
/// Linux environment (what it takes on disk, its history with Roll Back, how many commands
/// run at once now).
@MainActor
@Observable
final class AgentEnvironmentModel {
    enum HelperState: Equatable {
        case off, needsApproval, on, unavailable(String)

        var title: String {
            switch self {
            case .off: return "Off"
            case .needsApproval: return "Waiting for your approval"
            case .on: return "On"
            case .unavailable: return "Not available"
            }
        }

        var detail: String {
            switch self {
            case .off:
                return "Turn it on to let the agent run Mac commands with Full Access. Each app launch asks for "
                    + "Touch ID before the first one."
            case .needsApproval:
                return "Allow “AI Agent” in System Settings › General › Login Items, then come back."
            case .on:
                return "Mac commands run through it only while a workspace is in Full Access and you've confirmed "
                    + "with Touch ID since the app started."
            case .unavailable(let why):
                return "The helper can't run here: \(why)."
            }
        }
    }

    private(set) var helper: HelperState = .off
    private(set) var report: AgentVMRunner.EnvironmentReport?
    private(set) var message: String?
    private let helperService: FullAccessHelper
    private let runner: AgentVMRunner

    init(helper: FullAccessHelper = .shared, runner: AgentVMRunner = .shared) {
        helperService = helper
        self.runner = runner
    }

    func refresh() async {
        helper = Self.state(helperService.status)
        report = await runner.environmentReport()
    }

    static func state(_ registration: FullAccessHelper.Registration) -> HelperState {
        switch registration {
        case .off: return .off
        case .needsApproval: return .needsApproval
        case .on: return .on
        case .unavailable(let why): return .unavailable(why)
        }
    }

    func turnOn() async {
        do {
            try helperService.enable()
            message = nil
        } catch {
            message = "The helper couldn't be turned on: \(error.localizedDescription)"
        }
        await refresh()
        if helper == .needsApproval { helperService.openApprovalSettings() }
    }

    func turnOff() async {
        do {
            try await helperService.disable()
            message = nil
        } catch {
            message = "The helper couldn't be turned off: \(error.localizedDescription)"
        }
        await refresh()
    }

    func openApproval() { helperService.openApprovalSettings() }

    func rollBack(to snapshot: AgentVMRunner.EnvironmentReport.Snapshot) async {
        do {
            try await runner.rollback(to: snapshot.url)
            message = "The agent's environment is back as it was \(Self.when(snapshot.date))."
        } catch {
            message = "Roll back didn't happen: \(error)"
        }
        await refresh()
    }

    static func when(_ date: Date?) -> String {
        guard let date else { return "then" }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    static func size(_ bytes: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
}

struct AgentEnvironmentPane: View {
    @State private var model = AgentEnvironmentModel()
    @State private var confirmRollBack: AgentVMRunner.EnvironmentReport.Snapshot?

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            SettingsGroup(title: "Full Access Helper",
                          note: "Runs the agent's Mac commands for workspaces in Full Access.",
                          icon: .shield, tile: .graphite) {
                SettingsFormRow(icon: .shield, label: model.helper.title, sub: model.helper.detail) {
                    switch model.helper {
                    case .off:
                        Button("Turn On") { Task { await model.turnOn() } }
                            .buttonStyle(SettingsRowButtonStyle())
                    case .needsApproval:
                        HStack(spacing: 6) {
                            Button("Open Login Items") { model.openApproval() }
                                .buttonStyle(SettingsRowButtonStyle())
                            Button("Turn Off") { Task { await model.turnOff() } }
                                .buttonStyle(SettingsRowButtonStyle())
                        }
                    case .on:
                        Button("Turn Off") { Task { await model.turnOff() } }
                            .buttonStyle(SettingsRowButtonStyle())
                    case .unavailable:
                        EmptyView()
                    }
                }
            }

            SettingsGroup(title: "Agent’s Linux Environment",
                          note: "Where the agent runs commands, away from your Mac. Your folders are shared with it; "
                              + "its edits land with Undo.",
                          icon: .terminal, tile: .graphite) {
                if let report = model.report {
                    SettingsFormRow(icon: .cpu, label: report.imageInstalled ? "Installed" : "Not installed",
                                    sub: report.imageInstalled
                                        ? (report.running ? "Running" : "Starts with the next command")
                                        : "Commands run in the sandbox on your Mac until it's installed.")
                    SettingsRowDivider()
                    SettingsFormRow(icon: .folder, label: "Installed tools",
                                    sub: "\(AgentEnvironmentModel.size(report.diskBytes)) on disk")
                    SettingsRowDivider()
                    SettingsFormRow(icon: .sliders, label: "Commands at once",
                                    sub: report.governorLimit.map { limit in
                                        "Up to \(max(1, Int(limit))) now, set by how busy your Mac is"
                                    } ?? "Set by how busy your Mac is")
                } else {
                    SettingsFormRow(label: "Checking…")
                }
            }

            if let report = model.report, !report.snapshots.isEmpty {
                SettingsGroup(title: "Environment History",
                              note: "A restore point is saved before each install. Rolling back undoes the installs "
                                  + "after it; your folders aren't touched.",
                              icon: .history, tile: .gray) {
                    ForEach(Array(report.snapshots.enumerated()), id: \.element.id) { index, snapshot in
                        if index > 0 { SettingsRowDivider() }
                        SettingsFormRow(icon: .clock, label: AgentEnvironmentModel.when(snapshot.date),
                                        sub: AgentEnvironmentModel.size(snapshot.bytes)) {
                            Button("Roll Back…") { confirmRollBack = snapshot }
                                .buttonStyle(SettingsRowButtonStyle())
                        }
                    }
                }
            }

            if let message = model.message {
                Text(message)
                    .font(SettingsFonts.sub)
                    .foregroundStyle(Theme.fg2)
            }
        }
        .task { await model.refresh() }
        .confirmationDialog("Roll back the agent’s environment?",
                            isPresented: Binding(get: { confirmRollBack != nil },
                                                 set: { if !$0 { confirmRollBack = nil } }),
                            presenting: confirmRollBack) { snapshot in
            Button("Roll Back") { Task { await model.rollBack(to: snapshot) } }
            Button("Cancel", role: .cancel) {}
        } message: { snapshot in
            Text("Installs after \(AgentEnvironmentModel.when(snapshot.date)) are removed. Your folders aren’t touched.")
        }
    }
}
#endif
