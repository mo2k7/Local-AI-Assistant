import Foundation
import Testing
@testable import AIAgentApp

#if os(macOS)
import AppKit
#endif

@Suite("T02 composer model")
struct ComposerModelTests {

    @Test func agentStates() {
        #expect(ComposerAgentState.derive(status: .idle, hasPendingApproval: false, isSending: false) == .idle)
        #expect(ComposerAgentState.derive(status: .thinking, hasPendingApproval: false, isSending: false) == .running)
        #expect(ComposerAgentState.derive(status: .idle, hasPendingApproval: false, isSending: true) == .running)
        #expect(ComposerAgentState.derive(status: .callingTool(toolName: "x"), hasPendingApproval: true, isSending: false) == .waiting)
        #expect(ComposerAgentState.derive(status: .awaitingApproval(detail: ""), hasPendingApproval: false, isSending: false) == .waiting)
        // Plan Mode's "plan ready" waits for the owner's reply, which is sent as a prompt.
        #expect(ComposerAgentState.derive(status: .planReady(detail: ""), hasPendingApproval: false, isSending: false) == .replying)
        #expect(ComposerAgentState.running.isBusy && ComposerAgentState.waiting.isBusy)
        #expect(!ComposerAgentState.replying.isBusy)
    }

    @Test func correctionsAreNotFakedWhileItRuns() {
        // STUB(T02) R7: the field says corrections aren't available instead of pretending.
        #expect(ComposerText.placeholder(state: .running, mode: .direct) == ComposerCopy.correctionsUnavailable)
        #expect(ComposerText.placeholder(state: .waiting, mode: .plan) == ComposerCopy.correctionsUnavailable)
        let running = ComposerText.hints(state: .running, text: "", isFocused: true, hasLastMessage: true,
                                         menu: nil, isTalking: false)
        #expect(running.left == "⌘. Stop")
        #expect(!running.left.contains("correction") && !running.right.contains("correction"))
        let waiting = ComposerText.hints(state: .waiting, text: "", isFocused: false, hasLastMessage: false,
                                         menu: nil, isTalking: false)
        #expect(waiting.left == "Approve or deny above")
    }

    @Test func placeholdersAndHintsFollowTheCopyDeck() {
        #expect(ComposerText.placeholder(state: .idle, mode: .direct) == "Ask me anything…")
        #expect(ComposerText.placeholder(state: .idle, mode: .plan) == "Describe the outcome. You approve a plan first…")
        #expect(ComposerText.placeholder(state: .idle, mode: .teacher) == "Ask, and each step gets explained…")
        #expect(ComposerText.placeholder(state: .replying, mode: .direct) == "Reply, or tell it what to change…")

        let idle = ComposerText.hints(state: .idle, text: "", isFocused: false, hasLastMessage: false, menu: nil, isTalking: false)
        #expect(idle == ComposerHints(left: "Hold fn to talk · / Commands · @ Files", right: "⏎ Send · ⇧⏎ Newline"))
        let edit = ComposerText.hints(state: .idle, text: "", isFocused: true, hasLastMessage: true, menu: nil, isTalking: false)
        #expect(edit.left == "↑ Edit last message · / Commands · @ Files")
        let menu = ComposerText.hints(state: .idle, text: "/", isFocused: true, hasLastMessage: true,
                                      menu: .slash(query: ""), isTalking: false)
        #expect(menu.left == "↑↓ Choose · ⏎ Insert · Esc Close")
        let talking = ComposerText.hints(state: .idle, text: "", isFocused: true, hasLastMessage: false, menu: nil, isTalking: true)
        #expect(talking == ComposerHints(left: "Listening · release to stop · Esc cancels", right: ""))
        #expect(ComposerCopy.modeTip(.plan) == "Plan · Clarify, propose a plan, then apply · ⌘1 ⌘2 ⌘3")
        #expect(ComposerCopy.timer(7.9) == "0:07")
    }

    @Test func typedMenus() {
        #expect(ComposerMenus.typedMenu(for: "/") == .slash(query: ""))
        #expect(ComposerMenus.typedMenu(for: "/pl") == .slash(query: "pl"))
        #expect(ComposerMenus.typedMenu(for: "/plan now") == nil)
        #expect(ComposerMenus.typedMenu(for: "compare @sy") == .mention(query: "sy"))
        #expect(ComposerMenus.typedMenu(for: "@") == .mention(query: ""))
        #expect(ComposerMenus.typedMenu(for: "mail me@home") == nil)
        #expect(ComposerMenus.typedMenu(for: "hello") == nil)

        let plan = ComposerMenus.items(for: .slash(query: "pl"), context: ComposerContext())
        #expect(plan.map(\.title) == ["/plan"])
        #expect(plan.first?.action == .setMode(.plan))
        #expect(ComposerMenus.items(for: .slash(query: "zz"), context: ComposerContext()).isEmpty)

        #expect(ComposerMenus.textAfterPicking(from: .slash(query: "plan"), text: "/plan") == "")
        #expect(ComposerMenus.textAfterPicking(from: .mention(query: "sy"), text: "compare @sy") == "compare ")
    }

    @Test func menuSelectionSkipsUnavailableItemsAndWrapsInBothDirections() {
        let items = ComposerMenus.items(for: .plus, context: ComposerContext())
        let attach = items.firstIndex { $0.action == .chooseFiles }!
        let terminal = items.firstIndex { $0.action == .openTerminal }!
        #expect(ComposerMenus.selectedIndex(in: items, preferred: attach, movingBy: 1) == terminal)
        #expect(ComposerMenus.selectedIndex(in: items, preferred: terminal, movingBy: 1) == attach)
        #expect(ComposerMenus.selectedIndex(in: items, preferred: attach, movingBy: -1) == terminal)
        let unavailable = items.filter { !$0.isEnabled }
        #expect(ComposerMenus.selectedIndex(in: unavailable, preferred: 0) == nil)
        #expect(ComposerMenus.selectedIndex(in: [], preferred: 0, movingBy: -1) == nil)
    }

    @Test func menuHintsDescribeTheReturnKeyForEveryMenu() {
        let menus: [ComposerMenuKind] = [.plus, .mode, .slash(query: "p"), .mention(query: "")]
        for menu in menus {
            let hints = ComposerText.hints(state: .running, text: "draft", isFocused: true,
                                          hasLastMessage: true, menu: menu, isTalking: false,
                                          canSteer: true)
            #expect(hints == ComposerHints(left: ComposerCopy.hintMenu, right: ""))
        }
    }

    @MainActor @Test func compactComposerMovesActionsTogetherAndPreservesTheirSize() {
        let layout = ComposerFlowLayout(spacing: 4, alignsLastToTrailing: true)
        let controls = [CGSize(width: 218, height: 26), CGSize(width: 96, height: 28)]
        let wide = layout.arrange(controls, width: 363)
        #expect(wide.size == CGSize(width: 363, height: 28))
        #expect(wide.frames[1] == CGRect(x: 267, y: 0, width: 96, height: 28))
        let narrow = layout.arrange(controls, width: 263)
        #expect(narrow.size == CGSize(width: 263, height: 58))
        #expect(narrow.frames[1] == CGRect(x: 167, y: 30, width: 96, height: 28))
        #expect(layout.arrange(controls, width: nil).size == CGSize(width: 318, height: 28))
        #expect(layout.arrange(controls, width: .infinity).size == CGSize(width: 318, height: 28))
    }

    @Test func mentionsOfferOnlyTheRealPicker() {
        // STUB(T02) R10: no file index, so no invented files.
        let items = ComposerMenus.items(for: .mention(query: "tax"), context: ComposerContext())
        #expect(items.count == 1)
        #expect(items.first?.action == .chooseFiles)
    }

    @Test func stubsRenderAsUnavailable() {
        let empty = ComposerMenus.items(for: .plus, context: ComposerContext())
        let unavailable = empty.filter { !$0.isEnabled }.map(\.title)
        // T13: the two quick actions with no source in the app are left out, not faked.
        #expect(!empty.map(\.title).contains("Attach Finder Selection"))
        #expect(!empty.map(\.title).contains("Read My Screen"))
        // Nothing to repeat, paste or save yet: those say so instead of showing demo data.
        #expect(unavailable.contains("Repeat Last Task"))
        #expect(unavailable.contains("Use Clipboard"))
        #expect(unavailable.contains("New Note from Reply"))
        #expect(empty.first { $0.title == "Repeat Last Task" }?.sub == ComposerCopy.noLastTask)

        var ready = ComposerContext()
        ready.lastMessage = "Tidy Downloads"
        ready.clipboardPreview = "hello"
        ready.hasReplyToSave = true
        let items = ComposerMenus.items(for: .plus, context: ready)
        #expect(items.first { $0.title == "Repeat Last Task" }?.isEnabled == true)
        #expect(items.first { $0.title == "Use Clipboard" }?.sub == "hello")
        #expect(items.first { $0.title == "New Note from Reply" }?.isEnabled == true)
        #expect(items.map(\.title) == ["Add File or Folder…",
                                       "Use Clipboard", "Repeat Last Task", "Open Terminal Panel", "New Note from Reply"])
    }

    @Test func modeMenuSaysWhenItApplies() {
        var context = ComposerContext()
        context.agentState = .running
        let items = ComposerMenus.items(for: .mode, context: context)
        #expect(items.map(\.title) == ["Direct", "Plan", "Teacher"])
        #expect(items[1].sub == "Clarify, propose a plan, then apply · from your next message")
        #expect(ComposerMenus.title(for: .mode, busy: true) == "Mode · for your next message")
        #expect(ComposerMenus.title(for: .mode, busy: false) == "Mode")
    }

    @Test func sending() {
        #expect(ComposerText.outgoingPrompt(text: "  ", attachmentCount: 0) == nil)
        #expect(ComposerText.outgoingPrompt(text: "", attachmentCount: 2) == "See attached")
        #expect(ComposerText.outgoingPrompt(text: "hi", attachmentCount: 2) == "hi")
        #expect(ComposerText.appendingSpeech("skip the installers", to: "") == "Skip the installers")
        #expect(ComposerText.appendingSpeech("and this week", to: "Archive  ") == "Archive And this week")
        #expect(ComposerText.appendingSpeech("  ", to: "x") == "x")
    }

    #if os(macOS)
    @MainActor @Test func keys() {
        func key(_ code: UInt16, _ chars: String, _ flags: NSEvent.ModifierFlags = []) -> ComposerKey? {
            guard let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)
            else { return nil }
            return ComposerNSTextView.key(for: event)
        }
        #expect(key(36, "\r") == .submit)
        #expect(key(36, "\r", .shift) == nil)          // ⇧⏎ is a newline
        #expect(key(53, "\u{1b}") == .escape)
        #expect(key(126, "", [.numericPad, .function]) == .up)
        #expect(key(125, "", [.numericPad, .function]) == .down)
        #expect(key(47, ".", .command) == .commandPeriod)
        #expect(key(18, "1", .command) == .commandDigit(1))
        #expect(key(21, "4", .command) == nil)
        #expect(key(2, "d", [.command, .shift]) == .commandShiftD)
    }
    #endif
}
