//
//  ComposerView.swift
//  AIAgentUI
//
//  Redesign T02 (Surface 02 · 1b refined, reference/Composer.anatomy.md).
//  Text on top at full width; one row of controls under it inside the same
//  rounded field: +, mode pill, Deep Think, then mic and Send / Stop.
//
//  Wiring (all existing paths): Send → `AppState.sendPrompt`, Stop →
//  `AppState.cancel`, mode → `setExecutionMode` (`session.set_mode` on send),
//  Deep Think → `setDeepThinkEnabled` (persisted by AppState), files → the
//  existing attach list, voice → `PushToTalk`.
//

import SwiftUI

#if os(iOS)
import UIKit
#endif

/// One attached path, as the composer shows it.
struct ComposerAttachment: Identifiable, Equatable, Sendable {
    let id: String          // the path
    let label: String       // file name
    let isFolder: Bool
}

/// What the composer asks the app to do. Every closure runs an existing path.
struct ComposerActions {
    var send: @MainActor (_ edited: Bool) -> Void = { _ in }
    var stop: @MainActor () -> Void = {}
    var setMode: @MainActor (ExecutionMode) -> Void = { _ in }
    var toggleDeepThink: @MainActor () -> Void = {}
    var removeAttachment: @MainActor (String) -> Void = { _ in }
    var chooseFiles: @MainActor () -> Void = {}
    var clipboardText: @MainActor () -> String? = { nil }
    var openTerminal: @MainActor () -> Void = {}
    /// Saves the last reply as a note; calls back with the note's title when saved.
    var noteFromReply: @MainActor (_ done: @escaping @MainActor (String) -> Void) -> Void = { _ in }
    /// A correction to the running task (`prompt.steer`); nil when the backend can't take one.
    var steer: (@MainActor (_ text: String, _ how: SteerHow) async -> ComposerSteerResult)?
    /// Session 2: the chat's skill set (Code · Research · Assistant), and the task as a
    /// background run (⌘⌥⏎) instead of in this chat.
    var setSkillMode: @MainActor (SkillMode) -> Void = { _ in }
    var sendToBackground: (@MainActor (_ didSend: @escaping @MainActor () -> Void) -> Void)?
    /// Session 1: the paused task goes on (`prompt.continue`); nil when the backend can't.
    var continueTask: (@MainActor () -> Void)?
    /// Session 1, ⌘⌥P: the running task pauses after this step, or a paused (or pausing) one
    /// goes on; nil when the backend can't pause.
    var togglePause: (@MainActor () -> Void)?
    /// Session 7: Compact Now (`context.compact`); calls back with whether the backend took it
    /// and the note to show. Nil when the backend can't.
    var compactNow: (@MainActor (_ done: @escaping @MainActor (Bool, String) -> Void) -> Void)?
}

enum ComposerPalette {
    static func color(_ tone: ComposerTone) -> Color {
        switch tone {
        case .accent: return Theme.accent
        case .toolCall: return Theme.statusToolCall
        case .streaming: return Theme.statusStreaming
        case .info: return Theme.info
        case .neutral: return Theme.fg2
        }
    }
}

struct ComposerView: View {
    @Binding var text: String
    let state: ComposerAgentState
    let mode: ExecutionMode
    let deepThink: Bool
    /// Session 2: the chat's skill-mode pill (default Assistant).
    var skillMode: SkillMode = .assistant
    let attachments: [ComposerAttachment]
    var context: ComposerContext
    /// True while the field can't take input for another reason (history loading).
    var isInputBlocked: Bool = false
    var isStartingBackgroundRun = false
    /// Esc in the composer also stops a running task when nothing else on screen owns Esc.
    var allowsEscapeToStop: Bool = false
    /// A banner the host wants shown (drop target, error), or nil.
    var hostBanner: ComposerBanner?
    /// Dismisses `hostBanner` (its × button); nil hides the button.
    var onDismissHostBanner: (() -> Void)?
    var actions: ComposerActions
    /// Focus asked for from outside (`ChatState.composerFocusRequest`, T08 Q5).
    var externalFocusRequest: ComposerFocusRequest?
    /// "Paused after step 2" while the running task waits after a step (`prompt.pause`).
    var pausedLabel: String?
    /// Previews only: a menu to open, and spoken words to show as if listening.
    var previewMenu: ComposerMenuKind?
    var previewListening: String?

    @Environment(\.staticSnapshotRendering) private var staticText

    @StateObject private var voice = ComposerVoice()
    @ReducedMotion private var reduceMotion
    @State private var explicitMenu: ComposerMenuKind?
    @State private var menuIndex = 0
    @State private var typedMenuDismissed = false
    @State private var isFocused = false
    @State private var isEditing = false
    @State private var toast: ComposerBanner?
    @State private var toastTask: Task<Void, Never>?
    @State private var textHeight: CGFloat = ComposerTextMetrics.minTextHeight
    @State private var focusRequest = 0
    /// Where the next focus puts the caret (nil = end of the text).
    @State private var focusCaret: Int?
    @State private var isHovering = false
    /// fn talks only while the pointer is over the composer and the field is usable.
    @State private var voiceArmed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if let banner = activeBanner {
                ComposerBannerView(
                    banner: banner,
                    onDismiss: banner == hostBanner && toast == nil && !isEditing ? onDismissHostBanner : nil)
                    .transition(.riseIn())
            }
            field
            hintLine
        }
        .padding(EdgeInsets(top: 8, leading: 12, bottom: 10, trailing: 12))
        .overlay(alignment: .top) {
            Rectangle().fill(Theme.glassStroke).frame(height: Theme.Size.hairline)
        }
        .overlay(alignment: .top) {
            if let menu = currentMenu {
                let items = menuItems(menu)
                ComposerMenuView(
                    title: ComposerMenus.title(for: menu, busy: state.isBusy),
                    query: ComposerMenus.query(for: menu),
                    items: items,
                    selectedIndex: ComposerMenus.selectedIndex(in: items, preferred: menuIndex),
                    currentModeTitle: menu == .mode ? ComposerModeStyle.label(mode) : nil,
                    onHover: { menuIndex = $0 },
                    onPick: { pick($0, from: menu) }
                )
                .padding(.horizontal, 12)
                .fixedSize(horizontal: false, vertical: true)
                // bottom: calc(100% - 4px): the menu grows up from 4 pt below the composer's top.
                .frame(height: 0, alignment: .bottom)
                .offset(y: 4)
                .transition(.riseIn())
                .zIndex(6)
            }
        }
        .motionAnimation(Motion.rise, value: currentMenu)
        .motionAnimation(Motion.rise, value: activeBanner)
        .onHover { isHovering = $0 }
        .onAppear {
            configureVoice()
            #if DEBUG
            if let previewMenu { explicitMenu = previewMenu }
            if let previewListening { voice.simulateListening(previewListening) }
            #endif
        }
        .onDisappear {
            #if os(macOS)
            voice.stopFnMonitor()
            #endif
            voice.stopKeepingWords()
            toastTask?.cancel()
        }
        .onChange(of: text) { _, _ in
            menuIndex = 0
            typedMenuDismissed = false
            if explicitMenu == .plus || explicitMenu == .mode { explicitMenu = nil }
        }
        .onChange(of: state) { _, newState in
            if newState.isBusy { isEditing = false }
        }
        .onChange(of: isHovering && isEditable) { _, armed in
            voiceArmed = armed
            // The pointer over the field always comes before fn or the mic can talk: the
            // check for SpeechAnalyzer's model starts now, once per process.
            if armed { voice.prepare() }
        }
        .onChange(of: externalFocusRequest) { _, request in
            guard let request else { return }
            focusCaret = request.caretUTF16Offset
            focusRequest += 1
        }
        .background(shortcutButtons)
    }

    // MARK: Field

    private var field: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !attachments.isEmpty {
                ComposerFlowLayout(spacing: 5) {
                    ForEach(attachments) { attachment in
                        ComposerAttachmentChip(attachment: attachment) {
                            actions.removeAttachment(attachment.id)
                        }
                        .transition(.riseIn())
                    }
                }
                .padding(EdgeInsets(top: 2, leading: 1, bottom: 2, trailing: 0))
            }
            textArea
            controls
        }
        .padding(EdgeInsets(top: 6, leading: 7, bottom: 6, trailing: 6))
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.inputBackground))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(fieldStroke, lineWidth: 1))
        .overlay {
            if ringWidth > 0 {
                RoundedRectangle(cornerRadius: 12 + ringWidth, style: .continuous)
                    .strokeBorder(ringColor, lineWidth: ringWidth)
                    .padding(-ringWidth)
                    .allowsHitTesting(false)
            }
        }
        .animation(Motion.hover, value: isFocused)
        .animation(Motion.hover, value: voice.isTalking)
    }

    @ViewBuilder
    private var textArea: some View {
        if voice.showsLiveWords {
            SwiftUI.TimelineView(.periodic(from: .now, by: 0.5)) { context in
                // The caret blinks once a second (steady under Reduce Motion).
                let caretOn = reduceMotion || Int(context.date.timeIntervalSinceReferenceDate * 2) % 2 == 0
                (Text(verbatim: text + (text.isEmpty || voice.partial.isEmpty ? "" : " "))
                    .foregroundColor(Theme.fg1)
                 + Text(verbatim: voice.partial).foregroundColor(Theme.accent.ink(share: 0.75))
                 + Text(verbatim: "▏").foregroundColor(caretOn ? Theme.accent : Theme.clear))
                    .font(.system(size: ComposerTextMetrics.font))
                    .lineSpacing(ComposerTextMetrics.lineHeight - 17)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, minHeight: ComposerTextMetrics.minTextHeight, alignment: .topLeading)
            }
            .padding(EdgeInsets(top: 4, leading: 4, bottom: 2, trailing: 4))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: voice.isFinishing ? ComposerCopy.hintFinishing : ComposerCopy.hintTalking))
            .accessibilityValue(Text(verbatim: voice.partial))
        } else if staticText {
            // Snapshot rendering: AppKit text views don't draw in ImageRenderer.
            Text(verbatim: text.isEmpty ? ComposerText.placeholder(state: state, mode: mode, canSteer: canSteer) : text)
                .font(.system(size: ComposerTextMetrics.font))
                .foregroundStyle(text.isEmpty ? Theme.fg3 : Theme.fg1)
                .lineLimit(1...8)
                .frame(maxWidth: .infinity, minHeight: ComposerTextMetrics.minTextHeight, alignment: .topLeading)
                .padding(EdgeInsets(top: 4, leading: 4, bottom: 2, trailing: 4))
        } else {
            ComposerTextView(
                text: $text,
                placeholder: ComposerText.placeholder(state: state, mode: mode, canSteer: canSteer),
                isEditable: isEditable,
                isFocused: $isFocused,
                height: $textHeight,
                focusRequest: focusRequest,
                caretUTF16Offset: focusCaret,
                onKey: handleKey
            )
            .frame(height: textHeight)
            .padding(EdgeInsets(top: 4, leading: 4, bottom: 2, trailing: 4))
            // While it runs the field takes a correction (`prompt.steer`); a backend that
            // can't take one keeps it read-only and says so.
        }
    }

    private var controls: some View {
        // Keep Send and Stop together and reachable. A narrow panel can put the action
        // group on its own line without replacing the mic during a press-and-hold.
        ComposerFlowLayout(spacing: 4, alignsLastToTrailing: true) {
            options
            taskButtons
        }
    }

    private var options: some View {
        HStack(spacing: 4) {
            ComposerCircleButton(
                icon: .plus, size: 26, isActive: explicitMenu == .plus,
                help: ComposerCopy.quickActionsTip
            ) { toggleMenu(.plus) }
            #if os(macOS)
            .disabled(state == .waiting)
            #endif

            ComposerModePill(mode: mode) { toggleMenu(.mode) }
            #if os(macOS)
            .disabled(state == .waiting)
            #endif

            // When the row has no room for both pill names (the 300 pt minimum panel, or the
            // mic's timer while talking), Deep Think drops to its icon so the mode pill keeps
            // its whole name: the mode is always visible (Composer 1b; Q-QA-2). Only this pill
            // swaps, so the mic's press-and-hold gesture keeps its identity.
            ViewThatFits(in: .horizontal) {
                ComposerDeepThinkPill(isOn: deepThink) { actions.toggleDeepThink() }
                ComposerDeepThinkPill(isOn: deepThink, compact: true) { actions.toggleDeepThink() }
            }

            ComposerSkillModePill(mode: skillMode) { actions.setSkillMode($0) }
        }
    }

    private var taskButtons: some View {
        HStack(spacing: 4) {
            if actions.sendToBackground != nil,
               ComposerSteering.canSendToBackground(busy: state.isBusy, editable: isEditable, hasDraft: hasDraft) {
                ComposerCircleButton(
                    icon: .clock, size: 26, isActive: false, help: ComposerCopy.backgroundTip
                ) { sendToBackground() }
                .disabled(isStartingBackgroundRun)
            }

            ComposerMicButton(voice: voice, isEnabled: isEditable)

            if state.isBusy {
                if canSteer && hasSteerDraft {
                    ComposerSendButton(
                        hasDraft: true, tint: sendTint, help: ComposerCopy.sendCorrectionTip,
                        isEnabled: true
                    ) { steer(.nextStep) }
                }
                if let pausedLabel, let go = actions.continueTask {
                    ComposerCircleButton(icon: .play, size: 26, isActive: true,
                                         help: ComposerText.pauseButtonTip(pausedLabel)) { go() }
                }
                ComposerStopButton { actions.stop() }
            } else {
                ComposerSendButton(
                    hasDraft: hasDraft, tint: sendTint, help: ComposerCopy.sendTip,
                    isEnabled: hasDraft && isEditable && !isStartingBackgroundRun
                ) { send() }
            }
        }
    }

    private var hintLine: some View {
        let hints = ComposerText.hints(
            state: state, text: text, isFocused: isFocused, hasLastMessage: context.lastMessage != nil,
            menu: currentMenu, isTalking: voice.isTalking, canSteer: canSteer)
        let left = (state.isBusy ? pausedLabel.map(ComposerText.pausedHint) : nil) ?? hints.left
        return ComposerFlowLayout(spacing: 4, alignsLastToTrailing: !hints.right.isEmpty) {
            Text(verbatim: left)
                .fixedSize(horizontal: false, vertical: true)
            if !hints.right.isEmpty {
                Text(verbatim: hints.right)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.system(size: 10.5))
        .foregroundStyle(Theme.fg2)
        .padding(.horizontal, 4)
        .accessibilityElement(children: .combine)
    }

    // MARK: Derived

    private var isEditable: Bool { !isInputBlocked && (!state.isBusy || canSteer) }

    /// The task is running and the backend takes corrections.
    private var canSteer: Bool { state.isBusy && actions.steer != nil && !isInputBlocked }

    private var hasSteerDraft: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private var hasDraft: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty
    }

    private var sendTint: Color {
        mode == .direct ? Theme.accent : ComposerPalette.color(ComposerModeStyle.tone(mode)).ink
    }

    private var currentMenu: ComposerMenuKind? {
        #if os(macOS)
        if state == .waiting { return nil }
        #endif
        if voice.isTalking { return nil }
        if let explicitMenu { return explicitMenu }
        #if DEBUG
        if staticText, let previewMenu { return previewMenu }
        #endif
        // / and @ menus are for a new message, not a correction.
        if typedMenuDismissed || !isEditable || state.isBusy { return nil }
        return ComposerMenus.typedMenu(for: text)
    }

    private var activeBanner: ComposerBanner? {
        if isEditing { return .editing }
        if let toast { return toast }
        return hostBanner
    }

    private var fieldStroke: Color {
        if voice.isTalking { return Theme.accent.tint(60) }
        if isFocused { return Theme.accent.tint(52) }
        return Theme.glassStroke
    }

    private var ringWidth: CGFloat { voice.isTalking ? 3 : isFocused ? 1 : 0 }
    private var ringColor: Color { voice.isTalking ? Theme.accent.tint(14) : Theme.accent.tint(52) }

    private func menuItems(_ menu: ComposerMenuKind) -> [ComposerMenuItem] {
        var current = context
        current.mode = mode
        current.deepThink = deepThink
        current.agentState = state
        // The clipboard is read only while a menu that offers it is open.
        if current.clipboardPreview == nil, menu == .plus || menu.isSlash {
            current.clipboardPreview = actions.clipboardText()
                .map { $0.split(separator: "\n").first.map(String.init) ?? "" }
                .flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : TimelineFormat.display($0, limit: 48) }
        }
        return ComposerMenus.items(for: menu, context: current)
    }

    // MARK: Actions

    private func toggleMenu(_ kind: ComposerMenuKind) {
        explicitMenu = explicitMenu == kind ? nil : kind
        guard explicitMenu != nil else { return }
        menuIndex = kind == .mode ? ExecutionMode.allCases.firstIndex(of: mode) ?? 0 : 0
        focusCaret = nil
        focusRequest += 1
    }

    private func pick(_ item: ComposerMenuItem, from menu: ComposerMenuKind) {
        guard item.isEnabled else { return }
        text = ComposerMenus.textAfterPicking(from: menu, text: text)
        explicitMenu = nil
        typedMenuDismissed = false
        menuIndex = 0
        run(item.action)
        focusCaret = nil
        focusRequest += 1
    }

    private func run(_ action: ComposerAction) {
        switch action {
        case .setMode(let newMode): actions.setMode(newMode)
        case .toggleDeepThink: actions.toggleDeepThink()
        case .chooseFiles: actions.chooseFiles()
        case .useClipboard:
            if let clip = actions.clipboardText() { text = ComposerText.appendingSpeech(clip, to: text) }
        case .repeatLastTask:
            if let last = context.lastMessage { text = last }
        case .openTerminal:
            actions.openTerminal()
            flash(.ok(ComposerCopy.terminalPanelOpened))
        case .noteFromReply:
            actions.noteFromReply { title in
                flash(.ok(title.isEmpty ? ComposerCopy.savedToNotes : "\(ComposerCopy.savedToNotes) · “\(title)”"))
            }
        case .compactNow:
            actions.compactNow? { scheduled, note in flash(scheduled ? .ok(note) : .muted(note)) }
        case .unavailable:
            break
        }
    }

    private func send() {
        guard isEditable, !state.isBusy, !isStartingBackgroundRun,
              let prompt = ComposerText.outgoingPrompt(text: text, attachmentCount: attachments.count)
        else { return }
        if prompt != text { text = prompt }
        let edited = isEditing
        isEditing = false
        explicitMenu = nil
        typedMenuDismissed = false
        actions.send(edited)
    }

    /// Sends the field as a correction; the field clears at once and gets the note back if
    /// it wasn't sent (nothing typed is lost).
    private func steer(_ how: SteerHow) {
        guard canSteer, let steer = actions.steer else { return }
        let note = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !note.isEmpty else { return }
        text = ""
        explicitMenu = nil
        Task { @MainActor in
            let result = await steer(note, how)
            if result == .notSent {
                if text.isEmpty { text = note }
                flash(.muted(ComposerText.correctionFlash(result, how: how)))
            } else {
                flash(.ok(ComposerText.correctionFlash(result, how: how)))
            }
        }
    }

    /// Session 2: hand the draft to a background run; the chat stays free.
    private func sendToBackground() {
        guard !isStartingBackgroundRun, let start = actions.sendToBackground,
              ComposerSteering.canSendToBackground(busy: state.isBusy, editable: isEditable,
                                                   hasDraft: hasDraft) else { return }
        explicitMenu = nil
        start { flash(.ok(ComposerCopy.backgroundSent)) }
    }

    private func flash(_ banner: ComposerBanner) {
        toastTask?.cancel()
        toast = banner
        // Presentation only: the banner hides after 2 s.
        toastTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            toast = nil
        }
    }

    private func handleKey(_ key: ComposerKey) -> Bool {
        if let menu = currentMenu {
            let items = menuItems(menu)
            switch key {
            case .down, .up:
                if let next = ComposerMenus.selectedIndex(in: items, preferred: menuIndex,
                                                         movingBy: key == .down ? 1 : -1) {
                    menuIndex = next
                }
                return true
            case .submit, .tab:
                if let index = ComposerMenus.selectedIndex(in: items, preferred: menuIndex) {
                    pick(items[index], from: menu)
                }
                return true
            case .escape:
                if explicitMenu != nil { explicitMenu = nil } else { typedMenuDismissed = true }
                return true
            default:
                break
            }
        }
        switch ComposerSteering.action(for: key, busy: state.isBusy, canSteer: canSteer, hasDraft: hasSteerDraft) {
        case .steer(let how):
            steer(how)
            return true
        case .stop:
            actions.stop()
            return true
        case .none:
            break
        }
        switch key {
        case .commandPeriod:
            if state.isBusy { actions.stop() }
            return true
        case .commandDigit(let digit):
            let modes: [ExecutionMode] = [.direct, .plan, .teacher]
            actions.setMode(modes[digit - 1])
            return true
        case .commandShiftD:
            actions.toggleDeepThink()
            return true
        case .commandOptionReturn:
            sendToBackground()
            return true
        case .commandOptionP:
            guard state.isBusy, let toggle = actions.togglePause else { return false }
            toggle()
            return true
        default:
            break
        }

        switch key {
        case .escape:
            if voice.showsLiveWords {
                voice.cancel()
                flash(.muted(ComposerCopy.voiceCancelled))
                return true
            }
            if isEditing {
                isEditing = false
                text = ""
                return true
            }
            // Esc drops an unsent correction before it would stop the run.
            if canSteer, !text.isEmpty {
                text = ""
                return true
            }
            // Esc in the composer also stops a run, unless an approval card is waiting
            // (Esc = Deny there) or an overlay owns Esc.
            if state == .running, allowsEscapeToStop {
                actions.stop()
                return true
            }
            return false
        case .up:
            guard text.isEmpty, !state.isBusy, let last = context.lastMessage else { return false }
            isEditing = true
            text = last
            focusCaret = nil
            focusRequest += 1
            return true
        case .submit:
            if !state.isBusy { send() }
            return true
        default:
            return false
        }
    }

    private func configureVoice() {
        voice.onFinal = { words in text = ComposerText.appendingSpeech(words, to: text) }
        voice.onUnavailable = { reason in flash(.muted(reason)) }
        voice.prepare()
        voiceArmed = isHovering && isEditable
        #if os(macOS)
        voice.startFnMonitor { [armed = $voiceArmed] in armed.wrappedValue }
        #endif
    }

    /// ⌘1–3 and ⌘⇧D work while the field isn't focused too.
    private var shortcutButtons: some View {
        ZStack {
            ForEach(Array(ExecutionMode.allCases.enumerated()), id: \.element) { index, mode in
                Button("") { actions.setMode(mode) }
                    .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
            }
            Button("") { actions.toggleDeepThink() }
                .keyboardShortcut("d", modifiers: [.command, .shift])
        }
        .buttonStyle(.plain)
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

private extension ComposerMenuKind {
    var isSlash: Bool {
        if case .slash = self { return true }
        return false
    }

}

// MARK: - Snapshot rendering

private struct ComposerStaticTextKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Draw AppKit-backed pieces (text view, menus) as plain SwiftUI, for `ImageRenderer` snapshots.
    var staticSnapshotRendering: Bool {
        get { self[ComposerStaticTextKey.self] }
        set { self[ComposerStaticTextKey.self] = newValue }
    }
}

// MARK: - Banner

enum ComposerBanner: Equatable, Sendable {
    case editing
    case startingBackground
    case ok(String)
    case muted(String)
    case dropTarget(String)
    case error(String)

    var text: String {
        switch self {
        case .editing: return ComposerCopy.editingBanner
        case .startingBackground: return "Starting background run…"
        case .ok(let t), .muted(let t), .dropTarget(let t), .error(let t): return t
        }
    }

    var icon: IconKey {
        switch self {
        case .editing: return .pencil
        case .startingBackground: return .clock
        case .ok: return .check
        case .muted: return .x
        case .dropTarget: return .paperclip
        case .error: return .alert
        }
    }

    var kbd: String { self == .editing ? "Esc" : "" }
}

struct ComposerBannerView: View {
    let banner: ComposerBanner
    var onDismiss: (() -> Void)?

    var body: some View {
        HStack(spacing: 7) {
            Icon(banner.icon, size: 11, weight: .semibold)
                .foregroundStyle(tone)
            Text(verbatim: banner.text)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.fg1)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(banner.text)
            if !banner.kbd.isEmpty {
                Text(verbatim: banner.kbd)
                    .font(.system(size: 11, weight: .medium).monospaced())
                    .foregroundStyle(Theme.fg2)
            }
            if let onDismiss {
                Button(action: onDismiss) {
                    Icon(.x, size: 10, weight: .semibold)
                        .foregroundStyle(Theme.fg2)
                        .frame(width: 16, height: 16)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: "Dismiss"))
            }
        }
        .padding(EdgeInsets(top: 4, leading: 9, bottom: 4, trailing: 8))
        .frame(minHeight: 26)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(background))
        .accessibilityElement(children: .contain)
    }

    private var tone: Color {
        switch banner {
        case .ok: return Theme.success
        case .error: return Theme.danger
        case .dropTarget, .startingBackground: return Theme.accent
        case .editing, .muted: return Theme.fg2
        }
    }

    private var background: Color {
        switch banner {
        case .error: return Theme.danger.tint(8)
        case .dropTarget, .startingBackground: return Theme.accent.tint(8)
        default: return Theme.fg1.tint(5)
        }
    }
}

// MARK: - Menu

struct ComposerMenuView: View {
    @Environment(\.staticSnapshotRendering) private var staticRendering
    let title: String
    let query: String
    let items: [ComposerMenuItem]
    let selectedIndex: Int?
    let currentModeTitle: String?
    let onHover: (Int) -> Void
    let onPick: (ComposerMenuItem) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack {
                Text(verbatim: title)
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(0.5)
                    .textCase(.uppercase)
                Spacer(minLength: 8)
                Text(verbatim: query)
                    .font(.system(size: 10, weight: .medium).monospaced())
            }
            .foregroundStyle(Theme.fg2)
            .padding(EdgeInsets(top: 7, leading: 8, bottom: 5, trailing: 8))

            if items.count > Self.visibleRows, !staticRendering {
                // Long lists scroll (the panel can be as short as 400 pt) and follow ↑ / ↓.
                ScrollViewReader { proxy in
                    ScrollView { rows }
                        .frame(height: CGFloat(Self.visibleRows) * Self.rowHeight)
                        .onChange(of: selectedIndex) { _, index in
                            if let index { proxy.scrollTo(index, anchor: nil) }
                        }
                }
            } else {
                rows
            }

            if items.isEmpty {
                Text(verbatim: ComposerCopy.noMatches)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.fg2)
                    .padding(EdgeInsets(top: 8, leading: 8, bottom: 10, trailing: 8))
            }
        }
        .padding(5)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(.regularMaterial)
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.inputBackground))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Theme.depthFloatingStroke, lineWidth: Theme.Size.hairline)
        )
        .themeShadow(.floating)
    }

    private static let visibleRows = 6
    private static let rowHeight: CGFloat = 45

    private var rows: some View {
        VStack(alignment: .leading, spacing: 1) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                Button { onPick(item) } label: {
                    ComposerMenuRow(item: item)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(rowBackground(index: index, item: item))
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!item.isEnabled)
                .onHover { if $0 && item.isEnabled { onHover(index) } }
                .accessibilityAddTraits(index == selectedIndex ? .isSelected : [])
                .accessibilityLabel(Text(verbatim: "\(item.title), \(item.sub)"))
                .id(index)
            }
        }
    }

    private func rowBackground(index: Int, item: ComposerMenuItem) -> Color {
        if index == selectedIndex { return Theme.hoverBackground }
        if let currentModeTitle, item.title == currentModeTitle { return Theme.fg1.tint(5) }
        return Theme.clear
    }
}

private struct ComposerMenuRow: View {
    let item: ComposerMenuItem

    var body: some View {
        HStack(spacing: 10) {
            Icon(item.icon, size: 13, weight: .medium)
                .foregroundStyle(item.tone.map { ComposerPalette.color($0).ink } ?? Theme.fg2)
                .frame(width: 24, height: 24)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(item.tone.map { ComposerPalette.color($0).tint(13) } ?? Theme.fg1.tint(6))
                )
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: item.title)
                    .font(item.isMonospaced
                          ? .system(size: 13, weight: .medium).monospaced()
                          : .system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.fg1)
                    .lineLimit(1)
                Text(verbatim: item.sub)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.fg2)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(verbatim: item.kbd)
                .font(.system(size: 11, weight: .medium).monospaced())
                .foregroundStyle(Theme.fg2)
        }
        .padding(EdgeInsets(top: 6, leading: 8, bottom: 6, trailing: 8))
        .opacity(item.isEnabled ? 1 : 0.5)
    }
}

// MARK: - Controls

private struct ComposerCircleButton: View {
    let icon: IconKey
    let size: CGFloat
    let isActive: Bool
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Icon(icon, size: 12, weight: .medium)
                .foregroundStyle(hovering ? Theme.fg1 : Theme.fg2)
                .frame(width: size, height: size)
                .background(Circle().fill(hovering ? Theme.fg1.tint(8) : isActive ? Theme.fg1.tint(9) : Theme.clear))
                .overlay(Circle().strokeBorder(Theme.glassStroke, lineWidth: Theme.Size.hairline))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(Text(verbatim: help))
        .onHover { hovering = $0 }
        .animation(Motion.hover, value: hovering)
    }
}

struct ComposerModePill: View {
    let mode: ExecutionMode
    let action: () -> Void

    var body: some View {
        let tone = ComposerPalette.color(ComposerModeStyle.tone(mode))
        Button(action: action) {
            HStack(spacing: 5) {
                Icon(ComposerModeStyle.icon(mode), size: 12, weight: .semibold)
                Text(verbatim: ComposerModeStyle.label(mode))
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                    .fixedSize()
                Icon(.chevDown, size: 10, weight: .semibold)
                    .opacity(0.7)
            }
            .foregroundStyle(tone.ink)
            .padding(EdgeInsets(top: 0, leading: 8, bottom: 0, trailing: 7))
            .frame(height: 26)
            .background(Capsule().fill(tone.tint(12)))
            .overlay(Capsule().strokeBorder(tone.tint(22), lineWidth: Theme.Size.hairline))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(ComposerCopy.modeTip(mode))
        .accessibilityLabel(Text(verbatim: "Mode, \(ComposerModeStyle.label(mode))"))
        .accessibilityHint(Text(verbatim: ComposerModeStyle.sub(mode)))
        .motionAnimation(Motion.segment, value: mode)
    }
}

struct ComposerDeepThinkPill: View {
    let isOn: Bool
    /// Icon only (26 × 26), for a row too narrow for the label. Same tint, help and
    /// VoiceOver label.
    var compact = false
    let action: () -> Void

    var body: some View {
        let info = Theme.info
        Button(action: action) {
            HStack(spacing: 5) {
                Icon(.brain, size: 12, weight: .medium)
                if !compact {
                    Text(verbatim: ComposerCopy.deepThink)
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .foregroundStyle(isOn ? info.ink : Theme.fg2)
            .padding(compact ? EdgeInsets() : EdgeInsets(top: 0, leading: 8, bottom: 0, trailing: 9))
            .frame(minWidth: compact ? 26 : nil)
            .frame(height: 26)
            .background(Capsule().fill(isOn ? info.tint(12) : Theme.clear))
            .overlay(Capsule().strokeBorder(isOn ? info.tint(30) : Theme.glassStroke, lineWidth: Theme.Size.hairline))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(ComposerCopy.deepThinkTip)
        .accessibilityLabel(Text(verbatim: ComposerCopy.deepThink))
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .motionAnimation(Motion.segment, value: isOn)
    }
}

private struct ComposerMicButton: View {
    @ObservedObject var voice: ComposerVoice
    let isEnabled: Bool
    @State private var pressed = false
    @State private var hovering = false
    @ReducedMotion private var reduceMotion

    var body: some View {
        Group {
            if voice.isTalking {
                // At the 300 pt minimum panel the bars give way first, so the timer stays
                // whole on one line. Only the content swaps: the press-and-hold gesture below
                // stays on the same view.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                        Icon(.mic, size: 14, weight: .medium)
                        ComposerVoiceBars(reduceMotion: reduceMotion)
                        timer
                    }
                    HStack(spacing: 6) {
                        Icon(.mic, size: 14, weight: .medium)
                        timer
                    }
                }
            } else {
                Icon(.mic, size: 14, weight: .medium)
            }
        }
        .foregroundStyle(voice.isTalking ? Theme.onFill : Theme.fg2)
        .padding(.leading, voice.isTalking ? 8 : 0)
        .padding(.trailing, voice.isTalking ? 10 : 0)
        .frame(minWidth: 28, minHeight: 28, maxHeight: 28)
        .background(Capsule().fill(voice.isTalking ? Theme.accent : hovering ? Theme.fg1.tint(8) : Theme.clear))
        .contentShape(Capsule())
        .opacity(isEnabled ? 1 : 0.5)
        .onHover { hovering = $0 }
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    guard isEnabled, !pressed else { return }
                    pressed = true
                    voice.begin(fromKey: false)
                }
                .onEnded { _ in
                    pressed = false
                    voice.end()
                }
        )
        .help(ComposerCopy.micTip)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(voice.isTalking ? Text("Finish Dictation") : Text("Dictate a Message"))
        .accessibilityValue(voice.isTalking ? Text("Listening") : Text(""))
        .accessibilityHint(Text("Dictated words go into the message field."))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction {
            if voice.isTalking { voice.end() }
            else if isEnabled { voice.begin(fromKey: false) }
        }
        .disabled(!isEnabled && !voice.isTalking)
        .animation(Motion.hover, value: voice.isTalking)
    }

    private var timer: some View {
        SwiftUI.TimelineView(.periodic(from: .now, by: 0.25)) { context in
            Text(verbatim: ComposerCopy.timer(context.date.timeIntervalSince(voice.startedAt ?? context.date)))
                .font(.system(size: 11, weight: .medium).monospacedDigit().monospaced())
                .lineLimit(1)
                .fixedSize()
        }
    }
}

/// Ten 2 pt bars while listening (a listening cue, not a level meter).
private struct ComposerVoiceBars: View {
    let reduceMotion: Bool

    var body: some View {
        SwiftUI.TimelineView(.animation(minimumInterval: 1 / 15, paused: reduceMotion)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: 2) {
                ForEach(0..<10, id: \.self) { k in
                    RoundedRectangle(cornerRadius: 1)
                        .frame(width: 2, height: height(k, t))
                }
            }
            .frame(height: 14)
        }
    }

    private func height(_ k: Int, _ t: TimeInterval) -> CGFloat {
        if reduceMotion { return CGFloat(4 + (k % 3) * 3) }
        let a = abs(sin(t * 7 + Double(k) * 0.85))
        let b = 0.45 + 0.55 * abs(sin(t * 2.1 + Double(k)))
        return CGFloat(3 + (10 * a * b).rounded())
    }
}

private struct ComposerStopButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Icon(.stop, size: 10, weight: .semibold)
                .foregroundStyle(Theme.panelBackground)
                .frame(width: 28, height: 28)
                .background(Circle().fill(Theme.fg1))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(".", modifiers: .command)
        .help(ComposerCopy.stopTip)
        .accessibilityLabel(Text(verbatim: "Stop"))
        .transition(.popIn())
    }
}

private struct ComposerSendButton: View {
    let hasDraft: Bool
    let tint: Color
    let help: String
    let isEnabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Icon(.arrowUp, size: 12, weight: .semibold)
                .foregroundStyle(hasDraft ? Theme.onFill : Theme.fg3)
                .frame(width: 28, height: 28)
                .background(Circle().fill(hasDraft ? tint : Theme.fg1.tint(8)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .help(help)
        .accessibilityLabel(Text(verbatim: help))
        .animation(Motion.hover, value: hasDraft)
    }
}

private struct ComposerAttachmentChip: View {
    let attachment: ComposerAttachment
    let onRemove: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 5) {
            Icon(attachment.isFolder ? .folder : .file, size: 11, weight: .medium)
                .foregroundStyle(Theme.accent)
            Text(verbatim: attachment.label)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Theme.fg1)
                .lineLimit(1)
                .truncationMode(.tail)
            Button(action: onRemove) {
                Icon(.x, size: 10, weight: .semibold)
                    .foregroundStyle(Theme.fg2)
                    .frame(width: 16, height: 16)
                    .background(RoundedRectangle(cornerRadius: 4).fill(hovering ? Theme.fg1.tint(10) : Theme.clear))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .help(ComposerCopy.remove)
            .accessibilityLabel(Text(verbatim: "\(ComposerCopy.remove) \(attachment.label)"))
        }
        .padding(EdgeInsets(top: 0, leading: 7, bottom: 0, trailing: 4))
        .frame(height: 24)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.fg1.tint(5)))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
            .strokeBorder(Theme.glassStroke, lineWidth: Theme.Size.hairline))
        .help(attachment.id)
    }
}

/// Wraps attachment chips and composer controls using the same proposed widths for sizing
/// and placement. The trailing group stays at the right edge even when it needs another row.
struct ComposerFlowLayout: Layout {
    var spacing: CGFloat
    var alignsLastToTrailing = false

    struct Arrangement {
        let size: CGSize
        let frames: [CGRect]
    }

    func arrange(_ sizes: [CGSize], width: CGFloat?) -> Arrangement {
        let available = width.flatMap { $0.isFinite ? max(0, $0) : nil }
        var frames: [CGRect] = []
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, usedWidth: CGFloat = 0
        for (index, size) in sizes.enumerated() {
            if let available, x > 0, x + size.width > available {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            if let available, alignsLastToTrailing, index == sizes.count - 1 {
                x = max(x, available - size.width)
            }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            usedWidth = max(usedWidth, x + size.width)
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return Arrangement(size: CGSize(width: available ?? usedWidth, height: y + rowHeight),
                           frames: frames)
    }

    private func arrangement(for subviews: Subviews, width: CGFloat?) -> Arrangement {
        let finiteWidth = width.flatMap { $0.isFinite ? max(0, $0) : nil }
        let proposal = ProposedViewSize(width: finiteWidth, height: nil)
        return arrange(subviews.map { $0.sizeThatFits(proposal) }, width: finiteWidth)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrangement(for: subviews, width: proposal.width).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let frames = arrangement(for: subviews, width: bounds.width).frames
        for (view, frame) in zip(subviews, frames) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                       anchor: .topLeading, proposal: ProposedViewSize(frame.size))
        }
    }
}

/// Session 2 · The chat's skill set: skills tagged with `modes:` show only in theirs.
struct ComposerSkillModePill: View {
    let mode: SkillMode
    let onSelect: @MainActor (SkillMode) -> Void

    static func icon(_ mode: SkillMode) -> IconKey {
        switch mode {
        case .code: return .term
        case .research: return .globe
        case .assistant: return .spark
        }
    }

    var body: some View {
        Menu {
            ForEach(SkillMode.allCases) { option in
                Button {
                    onSelect(option)
                } label: {
                    Label(option.label, systemImage: Self.icon(option).systemName)
                }
            }
        } label: {
            HStack(spacing: 4) {
                Icon(Self.icon(mode), size: 11, weight: .medium)
                Text(mode.label)
                    .font(Theme.Fonts.buttonSmall)
            }
            .foregroundStyle(Theme.fg2)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(ComposerCopy.skillModeTip)
        .accessibilityLabel("Skills: \(mode.label)")
    }
}
