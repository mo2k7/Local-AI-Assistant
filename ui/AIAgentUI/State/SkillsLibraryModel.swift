//
//  SkillsLibraryModel.swift
//  AIAgentUI
//
//  Session 2 · Settings › Skills: the library grouped Global first, then each granted folder;
//  toggles (optimistic, reverted on error), review + approve/deny of an exact content hash,
//  import (GitHub link or zip) with a preview before anything is saved, export and remove.
//  Every skill — global ones too — is approved per content hash; app imports are approved at
//  install because the owner saw the preview (docs/skills-inbox-protocol.md §1.1).
//

import Foundation

@MainActor
final class SkillsLibraryModel: ObservableObject {
    static let shared = SkillsLibraryModel()

    struct Section: Identifiable, Equatable {
        let id: String
        let title: String
        let skills: [SkillEntryWire]
    }

    @Published private(set) var skills: [SkillEntryWire] = []
    @Published private(set) var review: SkillReviewWire?
    @Published private(set) var importPreview: SkillImportPreviewWire?
    @Published private(set) var isLoading = false
    @Published var errorMessage: String?

    private var transportOverride: SkillsInboxTransport?
    private var transport: SkillsInboxTransport? {
        transportOverride ?? AppState.shared.ipcClientForSkillsInbox
    }

    init(transport: SkillsInboxTransport? = nil) {
        self.transportOverride = transport
    }

    // MARK: Reading

    var sections: [Section] {
        let sorted = skills.sorted { $0.name < $1.name }
        var result: [Section] = []
        let global = sorted.filter { $0.scope == "global" }
        if !global.isEmpty { result.append(Section(id: "global", title: "Global", skills: global)) }
        let labels = Set(sorted.filter { $0.scope != "global" }.map(\.rootLabel)).sorted()
        for label in labels {
            result.append(Section(id: "project:\(label)", title: label,
                                  skills: sorted.filter { $0.scope != "global" && $0.rootLabel == label }))
        }
        return result
    }

    var needsReviewCount: Int { skills.filter { $0.status == "needs_review" }.count }

    static func statusLabel(_ status: String) -> String {
        switch status {
        case "enabled": return "Enabled"
        case "disabled": return "Off"
        case "needs_review": return "Needs Review"
        case "denied": return "Denied"
        default: return "Problem"
        }
    }

    static func modesLabel(_ modes: [String]) -> String {
        let labels = modes.compactMap { SkillMode(rawValue: $0)?.label }
        return labels.isEmpty ? "All modes" : labels.joined(separator: " · ")
    }

    /// Only a skill whose current content is approved can be switched on or off.
    static func canToggle(_ skill: SkillEntryWire) -> Bool {
        skill.status == "enabled" || skill.status == "disabled"
    }

    // MARK: Loading

    func reload() async {
        guard let transport else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            skills = try await transport.listSkills()
        } catch {
            errorMessage = error.skillsInboxMessage
        }
    }

    // MARK: Toggles

    func setEnabled(key: String, enabled: Bool) async {
        guard let transport, let index = skills.firstIndex(where: { $0.key == key }) else { return }
        let before = skills[index]
        skills[index].enabled = enabled
        skills[index].status = enabled ? "enabled" : "disabled"
        do {
            let updated = try await transport.setSkillEnabled(key: key, enabled: enabled,
                                                               workspaceID: nil)
            if let current = skills.firstIndex(where: { $0.key == key }) { skills[current] = updated }
            errorMessage = nil
        } catch {
            if let current = skills.firstIndex(where: { $0.key == key }) { skills[current] = before }
            errorMessage = error.skillsInboxMessage
        }
    }

    // MARK: Review

    func openReview(key: String) async {
        guard let transport else { return }
        do {
            review = try await transport.reviewSkill(key: key)
        } catch {
            errorMessage = error.skillsInboxMessage
        }
    }

    func closeReview() { review = nil }

    /// Approve or deny exactly the reviewed content (its hash). A review that can't show every
    /// file can only be denied.
    func decideReview(approve: Bool) async {
        guard let transport, let review else { return }
        if approve && !review.approvable { return }
        do {
            let updated = try await transport.decideSkill(key: review.key,
                                                          contentHash: review.contentHash,
                                                          approve: approve)
            if let index = skills.firstIndex(where: { $0.key == updated.key }) {
                skills[index] = updated
            }
            self.review = nil
            errorMessage = nil
        } catch {
            errorMessage = error.skillsInboxMessage
        }
    }

    // MARK: Import, export, remove

    func preview(githubURL: String) async {
        guard let transport else { return }
        let link = githubURL.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            importPreview = try await transport.previewSkillImport(githubURL: link)
            errorMessage = nil
        } catch {
            importPreview = nil
            errorMessage = error.skillsInboxMessage
        }
    }

    func preview(zip: Data) async {
        guard let transport else { return }
        do {
            importPreview = try await transport.previewSkillImport(zip: zip)
            errorMessage = nil
        } catch {
            importPreview = nil
            errorMessage = error.skillsInboxMessage
        }
    }

    func cancelImport() { importPreview = nil }

    /// Saves exactly the previewed skill. Returns whether it was added.
    func confirmImport(replace: Bool) async -> Bool {
        guard let transport, let preview = importPreview, preview.approvable else { return false }
        do {
            _ = try await transport.confirmSkillImport(stagingID: preview.stagingID, replace: replace)
            importPreview = nil
            errorMessage = nil
            await reload()
            return true
        } catch {
            errorMessage = error.skillsInboxMessage
            return false
        }
    }

    func export(key: String) async -> (filename: String, data: Data)? {
        guard let transport else { return nil }
        do {
            return try await transport.exportSkill(key: key)
        } catch {
            errorMessage = error.skillsInboxMessage
            return nil
        }
    }

    func remove(key: String) async {
        guard let transport else { return }
        do {
            try await transport.removeSkill(key: key)
            skills.removeAll { $0.key == key }
        } catch {
            errorMessage = error.skillsInboxMessage
        }
    }
}
