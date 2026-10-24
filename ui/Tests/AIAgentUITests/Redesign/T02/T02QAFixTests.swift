import Foundation
import SwiftUI
import Testing
@testable import AIAgentApp

#if os(macOS)
import AppKit

/// Fix B · the T13-QA items routed to the main panel (01) and the composer (02):
/// Q-01-1, Q-01-2, Q-02-1…4, Q-QA-2, Q-QA-3 and Q-QA-colour.
@Suite("T02 · QA fixes")
@MainActor
struct T02QAFixTests {

    // MARK: Q-01-1 · the approval node and headline are drawn once

    @Test func theTimelineHostsTheBareCardUnderItsOwnNode() throws {
        let nodes = try TimelineLivePathTests.source("Views/Timeline/TimelineNodeViews.swift")
        // The card's own node / headline (`.inline`) is never used by the timeline.
        #expect(nodes.contains("style: .bare,"))
        #expect(!nodes.contains("style: .inline"))
        // C16: the `.bare` card itself says it denies itself (fix A), so the row must not repeat it.
        #expect(!nodes.contains("ApprovalCardCopy.noDeadline"))
    }

    @Test func theApprovalNodeBecomesTheDoneNodeOnceAnswered() {
        let allowed = TimelineNodeLook.approvalDone(.allowOnce)
        #expect(allowed.glyph == .icon(.check, size: 11, weight: .semibold))
        #expect(TimelineNodeLook.approvalDone(.alwaysAllow).glyph == allowed.glyph)
        let denied = TimelineNodeLook.approvalDone(.deny)
        #expect(denied.glyph == .icon(.x, size: 11, weight: .semibold))
        #expect(TimelineNodeLook.approvalDone(.timedOut).glyph == denied.glyph)
        // Pending keeps the waiting disc with its halo.
        let request = IntegrationFixtures.request("a-1", risk: .medium)
        let pending = TimelineNodeLook(.approvalPending(request: request, since: nil))
        #expect(pending.halo == .waiting)
    }

    @Test func doneRowSaysWhatHappenedAndHowLongItWaited() async {
        let model = IntegrationFixtures.registry()
            .model(for: IntegrationFixtures.request("a-2"), responder: RecordingResponder())
        #expect(ApprovalCardPresentation(model: model).isOpen)
        model.choose(.deny)
        await model.settled()
        let presentation = ApprovalCardPresentation(model: model)
        #expect(!presentation.isOpen)
        #expect(presentation.headline == ApprovalCardCopy.deniedByYou)
        #expect(presentation.timer(remaining: nil).text.hasPrefix("after "))
    }

    // MARK: Q-01-2 · ⌘K keycap text is fg-2

    @Test func paletteKeycapUsesSecondaryInk() throws {
        let welcome = try TimelineLivePathTests.source("Views/Components/WelcomeView.swift")
        #expect(welcome.contains(".font(.system(size: 11, weight: .medium).monospaced())\n                        .foregroundStyle(Theme.fg2)"))
        #expect(!welcome.contains("STUB(T03)"))
    }

    // MARK: Q-QA-3 · the welcome block never pushes the composer out at 300 × 400

    @Test func welcomeNeverOutgrowsItsSpaceAtTheMinimumPanel() throws {
        // Header 52 + hairline, composer ≈ 100: the welcome gets ≈ 248 of 400.
        let probe = VStack(spacing: 0) {
            WelcomeView(executionMode: .direct, onSuggestionTapped: { _ in })
            Rectangle().fill(Color(red: 1, green: 0, blue: 0)).frame(height: 100)
        }
        .frame(width: 300, height: 348)
        .environment(\.staticSnapshotRendering, true)
        let renderer = ImageRenderer(content: probe)
        renderer.scale = 1
        let image = try #require(renderer.cgImage)
        #expect(image.height == 348)
        let rep = NSBitmapImageRep(cgImage: image)
        // The stand-in composer is whole: its last row is still drawn.
        let bottom = try #require(rep.colorAt(x: 150, y: 346)?.usingColorSpace(.deviceRGB))
        #expect(bottom.redComponent > 0.8 && bottom.greenComponent < 0.4 && bottom.blueComponent < 0.4, "\(bottom)")
        let top = try #require(rep.colorAt(x: 150, y: 249)?.usingColorSpace(.deviceRGB))
        #expect(top.redComponent > 0.8 && top.greenComponent < 0.4 && top.blueComponent < 0.4, "\(top)")
    }

    @Test func liveWelcomeScrollsInsteadOfClipping() throws {
        let welcome = try TimelineLivePathTests.source("Views/Components/WelcomeView.swift")
        // An exact container height would clip a taller block with nothing to scroll.
        #expect(!welcome.contains("containerRelativeFrame(.vertical"))
        #expect(welcome.contains(".frame(minHeight: proxy.size.height, alignment: .center)"))
    }

    // MARK: Q-QA-2 · the mode pill keeps its whole name at 300 pt

    @Test func modePillKeepsItsNameAtTheMinimumPanel() {
        func width<V: View>(_ view: V) -> CGFloat { NSHostingView(rootView: view).fittingSize.width }
        // 300 pt panel − composer padding 12 + 12 − field padding 7 + 6.
        let available: CGFloat = 300 - 24 - 13
        let full = width(ComposerDeepThinkPill(isOn: true) {})
        let compact = width(ComposerDeepThinkPill(isOn: true, compact: true) {})
        #expect(compact == 26)
        #expect(full > compact)
        for mode in ExecutionMode.allCases {
            let pill = width(ComposerModePill(mode: mode) {})
            // + (26), mode pill, icon-only Deep Think, mic (28), Send (28), 5 gaps of 4.
            let row: CGFloat = 26 + pill + compact + 28 + 28 + 20
            #expect(row <= available, "\(mode): \(pill)")
        }
        // At 300 pt the full row doesn't fit, so ViewThatFits must fall back.
        let direct = width(ComposerModePill(mode: .direct) {})
        let fullRow: CGFloat = 26 + direct + full + 28 + 28 + 20
        #expect(fullRow > available)
    }

    @Test func onlyTheDeepThinkPillSwaps() throws {
        let composer = try TimelineLivePathTests.source("Views/Composer/ComposerView.swift")
        #expect(composer.contains("ViewThatFits(in: .horizontal) {\n                ComposerDeepThinkPill(isOn: deepThink) { actions.toggleDeepThink() }\n                ComposerDeepThinkPill(isOn: deepThink, compact: true) { actions.toggleDeepThink() }\n            }"))
        // The compact pill keeps its VoiceOver label and help.
        #expect(composer.contains(".accessibilityLabel(Text(verbatim: ComposerCopy.deepThink))"))
        #expect(composer.contains(".help(ComposerCopy.deepThinkTip)"))
    }

    // MARK: Q-02-1 · "2 h ago"

    @Test func lastTaskAgeUsesTheDeckForm() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        #expect(ComposerCopy.age(of: now.addingTimeInterval(-2 * 3600 - 120), now: now) == "2 h ago")
        #expect(ComposerCopy.age(of: now.addingTimeInterval(-5 * 60), now: now) == "5 min ago")
        #expect(ComposerCopy.age(of: now.addingTimeInterval(-20), now: now) == "just now")
        #expect(ComposerCopy.age(of: now.addingTimeInterval(-3 * 86_400), now: now) == "3 d ago")
        #expect(ComposerCopy.age(of: now.addingTimeInterval(60), now: now) == "just now")
        let input = try? TimelineLivePathTests.source("Views/MainInputAreaView.swift")
        #expect(input?.contains("ComposerCopy.age(of: $0.timestamp)") == true)
        #expect(input?.contains("RelativeDateTimeFormatter") == false)
    }

    // MARK: Q-02-2 / Q-02-3 / Q-02-4

    @Test func talkingMicAndChipsFollowTheAnatomy() throws {
        let composer = try TimelineLivePathTests.source("Views/Composer/ComposerView.swift")
        // Timer on one line; mic padding 0 10 0 8 while talking.
        #expect(composer.contains(".font(.system(size: 11, weight: .medium).monospacedDigit().monospaced())\n                .lineLimit(1)\n                .fixedSize()"))
        // At the minimum panel the listening bars give way before the timer.
        #expect(composer.contains("HStack(spacing: 6) {\n                        Icon(.mic, size: 14, weight: .medium)\n                        timer\n                    }"))
        #expect(composer.contains(".padding(.leading, voice.isTalking ? 8 : 0)\n        .padding(.trailing, voice.isTalking ? 10 : 0)"))
        // Chip names cut at the tail.
        #expect(!composer.contains(".truncationMode(.middle)"))
    }

    // MARK: Q-QA-colour

    @Test func whiteOnFillGoesThroughTheTheme() throws {
        for path in ["Views/Composer/ComposerView.swift", "Views/Timeline/TimelineNodeViews.swift",
                     "Views/Palette/PalettePreviewCard.swift"] {
            let text = try TimelineLivePathTests.source(path)
            #expect(!text.contains("Color.white"), "\(path)")
        }
        let content = try TimelineLivePathTests.source("Views/MainContentAreaView.swift")
        #expect(!content.contains(".shadow(color:"))
        #expect(content.contains(".themeShadow(.base)"))
    }
}
#endif
