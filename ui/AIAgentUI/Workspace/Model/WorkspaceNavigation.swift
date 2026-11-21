//
//  WorkspaceNavigation.swift
//  AIAgentUI
//
//  Session 4. Where the workspace window is (sidebar destination), which run is selected
//  (its inspector is open) and which run the composer steers. ⌘1…⌘9 select a live run by
//  its stable number and jump to its workspace's board; Esc lets go of the steer target
//  first, then leaves Focus mode.
//

import Foundation
import Observation

enum WorkspaceDestination: Hashable, Sendable {
    case inbox
    case mission
    case board(String)
    case history(String)
    case skills
    case settings
    case terminal
    /// Projects (Session 4): a project's page (instructions, folders, chats, runs).
    case project(String)
    /// A chat (session) in the window's chat surface.
    case chat(String)
    /// View all: every chat of a project, or every normal chat (nil).
    case allChats(String?)
    /// Session 6: the Usage page (today and this month, by model and by chat).
    case usage
}

@MainActor
@Observable
final class WorkspaceNavigation {
    var destination: WorkspaceDestination = .board(Workspace.generalID) {
        didSet {
            guard oldValue != destination else { return }
            focusMode = false
            if case .board(let workspaceID) = destination, let selectedWorkspaceID,
               workspaceID != selectedWorkspaceID {
                clearSelection()
            }
        }
    }
    private(set) var selectedRunID: String?
    @ObservationIgnored private var selectedWorkspaceID: String?
    @ObservationIgnored var onSelectRun: ((RunID) -> Void)?
    var inspectorVisible = false
    /// ⌘⇧F: hide everything but the selected agent (Session 3's FocusModeModel when it lands).
    var focusMode = false
    private(set) var numbering = RunNumbering()

    let steering: SteeringController

    init(steering: SteeringController) {
        self.steering = steering
    }

    func revealTerminal() {
        focusMode = false
        destination = .terminal
    }

    /// A click on a card, inspector header, timeline row or computer-use cursor.
    func selectRun(_ id: String, workspaceID: String, info: SteerTargetInfo?) {
        selectedRunID = id
        selectedWorkspaceID = workspaceID
        inspectorVisible = true
        steering.select(info)
        onSelectRun?(id)
    }

    func commandNumber(_ number: Int, lookup: (String) -> (workspaceID: String, info: SteerTargetInfo)?) {
        guard let id = numbering.run(forNumber: number), let found = lookup(id) else { return }
        destination = .board(found.workspaceID)
        selectRun(id, workspaceID: found.workspaceID, info: found.info)
    }

    /// Returns false when there was nothing to let go of (the caller may pass Esc on).
    func escape() -> Bool {
        if steering.target != nil {
            steering.letGo()
            return true
        }
        if focusMode {
            focusMode = false
            return true
        }
        return false
    }

    /// `liveIDs` in admission order; `existing` every run the app still knows.
    func reconcile(liveIDs: [String], existing: Set<String>) {
        numbering.reconcile(live: liveIDs)
        if let target = steering.target?.id, !existing.contains(target) { steering.letGo() }
        if let selectedRunID, !existing.contains(selectedRunID) {
            clearSelection()
        }
    }

    private func clearSelection() {
        if steering.target?.id == selectedRunID { steering.letGo() }
        selectedRunID = nil
        selectedWorkspaceID = nil
        inspectorVisible = false
        focusMode = false
    }
}
