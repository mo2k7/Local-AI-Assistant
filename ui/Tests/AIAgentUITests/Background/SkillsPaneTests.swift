#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import AIAgentApp

@MainActor
func renderOffscreen<V: View>(_ root: V, size: CGSize, dark: Bool) async throws -> Data {
    let view = NSHostingView(rootView: root
        .frame(width: size.width, height: size.height)
        .environment(\.colorScheme, dark ? .dark : .light))
    view.frame = NSRect(origin: .zero, size: size)
    let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered,
                          defer: false)
    window.isReleasedWhenClosed = false
    window.alphaValue = 0
    window.ignoresMouseEvents = true
    window.hasShadow = false
    defer { window.orderOut(nil); window.close() }
    window.contentView = view
    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    view.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(150))
    view.layoutSubtreeIfNeeded()
    let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: bitmap)
    return try #require(bitmap.representation(using: .png, properties: [:]))
}

@MainActor
@Suite struct SkillsPaneTests {
    @Test func reviewContentKeepsTextVerbatimAndMarksUnshown() {
        let lines = SkillReviewContent.lines([
            SkillFileWire(path: "SKILL.md", text: "---\n  indented: yes\n---\n\nBody  \n",
                          shown: true, note: nil),
            SkillFileWire(path: "logo.png", text: nil, shown: false, note: "Not text (6 bytes)"),
        ])
        #expect(lines[0].body == "---\n  indented: yes\n---\n\nBody  \n" && lines[0].shown)
        #expect(lines[1].body == "Not text (6 bytes)" && !lines[1].shown)
    }

    @Test func statusColoursAndSectionNotes() {
        #expect(SkillsPane.statusColor("enabled") == Theme.success)
        #expect(SkillsPane.statusColor("needs_review") == Theme.warning)
        #expect(SkillsPane.statusColor("invalid") == Theme.danger)
        let global = SkillsLibraryModel.Section(id: "global", title: "Global", skills: [])
        #expect(SkillsPane.note(for: global).contains("~/.aiagent/skills"))
        // Skills is its own window (Session 4's sidebar destination), not a Settings pane:
        // the Settings 1a sidebar stays exactly as approved.
        #expect(!SettingsPane.allCases.map(\.rawValue).contains("skills"))
    }

    @Test func rendersLightDarkAndReduceMotion() async throws {
        let transport = FakeSkillsInboxTransport()
        transport.skills = [
            .sample(key: "global:lab-report", name: "lab-report", modes: ["research"]),
            .sample(key: "project:1:titrate", name: "titrate", scope: "project",
                    rootLabel: "chem-lab", status: "needs_review"),
        ]
        transport.review = SkillReviewWire(
            key: "project:1:titrate", name: "titrate", contentHash: "h", skillMD: "---",
            files: [SkillFileWire(path: "SKILL.md", text: "---\nname: titrate\n---\nSteps",
                                  shown: true, note: nil)],
            approvable: true, problem: nil)
        let model = SkillsLibraryModel(transport: transport)
        await model.reload()
        await model.openReview(key: "project:1:titrate")
        for dark in [false, true] {
            let png = try await renderOffscreen(ScrollView { SkillsPane(model: model) },
                                                size: CGSize(width: 560, height: 900), dark: dark)
            #expect(png.count > 10_000)
        }
        let reduced = try await renderOffscreen(
            ScrollView { SkillsPane(model: model) }.forceReducedMotion(),
            size: CGSize(width: 560, height: 900), dark: false)
        #expect(reduced.count > 10_000)
    }
}
#endif
