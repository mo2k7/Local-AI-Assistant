//
//  OnboardingView.swift
//  AIAgentUI
//
//  Redesign (T12) First run 1a "Setup window, step by step" (reference/Onboarding.anatomy.md,
//  variant "a"; rows in SetupRows.swift). A 720 × 520 window shown before the panel on first
//  launch: a 210 pt rail (Welcome, Connect Gemini, Folders, Mac Permissions, How It Asks,
//  Shortcut, Ready) and the step on the right with equal Back / Continue.
//
//  T13 shows it in a `Window` scene gated by `@AppStorage("didOnboard")` and calls
//  `onFinish` from Open AI Agent (handoff/requests/T12.md).
//

#if os(macOS)
import AppKit
import SwiftUI

struct OnboardingView: View {
    @State private var model: OnboardingModel
    private let onFinish: @MainActor () -> Void
    private let onOpenSettings: @MainActor (SettingsDeepLink) -> Void

    static let windowSize = CGSize(width: 720, height: 520)

    /// The live setup window: the app's key path, `PermissionsManager`, Settings' live
    /// `PermissionStore`. `onFinish` runs on Open AI Agent (Ready); `onOpenSettings` opens a
    /// Settings pane (Change Shortcut… → General).
    init(onFinish: @escaping @MainActor () -> Void,
         onOpenSettings: @escaping @MainActor (SettingsDeepLink) -> Void) {
        self.init(model: .live(), onFinish: onFinish, onOpenSettings: onOpenSettings)
    }

    /// With an injected model (T13 can pass Settings' `PermissionStore` through
    /// `OnboardingModel.live(folders:)`; previews and tests pass in-memory services).
    init(model: OnboardingModel,
         onFinish: @escaping @MainActor () -> Void,
         onOpenSettings: @escaping @MainActor (SettingsDeepLink) -> Void) {
        _model = State(initialValue: model)
        self.onFinish = onFinish
        self.onOpenSettings = onOpenSettings
    }

    var body: some View {
        OnboardingWindowContent(model: model, onFinish: onFinish, onOpenSettings: onOpenSettings)
            .frame(width: Self.windowSize.width, height: Self.windowSize.height)
            .background {
                // Glass: material + 135° glass-highlight → clear at 50% (the window draws its
                // own corners, stroke and shadow).
                ZStack {
                    Rectangle().fill(GlassDepth.base.material)
                    LinearGradient(stops: [.init(color: Theme.glassHighlight, location: 0),
                                           .init(color: Theme.clear, location: 0.5)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                }
            }
    }
}

// MARK: - Window content

struct OnboardingWindowContent: View {
    @Bindable var model: OnboardingModel
    let onFinish: @MainActor () -> Void
    let onOpenSettings: @MainActor (SettingsDeepLink) -> Void

    @ReducedMotion private var reduceMotion
    @State private var keyMonitor = OnboardingKeyMonitor()

    var body: some View {
        HStack(spacing: 0) {
            OnboardingRail(model: model, go: go)
            VStack(spacing: 0) {
                ScrollView {
                    stepContent
                        .id(model.step)
                        .transition(AsymmetricTransition(insertion: RiseInTransition(offset: 5), removal: IdentityTransition()))
                        .padding(EdgeInsets(top: 40, leading: 36, bottom: 18, trailing: 36))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollIndicators(.automatic)
                footer
            }
            .frame(maxWidth: .infinity)
        }
        .foregroundStyle(Theme.fg1)
        .task { await model.folders.reloadFolders() }
        .task(id: model.step) { await stepTask(model.step) }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await model.ownerReturned() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .panelHotkeyPressed)) { _ in
            model.shortcutPressed()
        }
        .onAppear { keyMonitor.start { model.shortcutPressed() } }
        .onDisappear { keyMonitor.stop() }
    }

    /// Per-step work while the step is visible: prefill the key, poll Mac permissions (they
    /// stop when the step changes), refresh the counts Ready reports.
    private func stepTask(_ step: OnboardingStep) async {
        switch step {
        case .gemini:
            await model.loadStoredKey()
        case .mac:
            while !Task.isCancelled {
                await model.refreshPermissions()
                try? await Task.sleep(for: .seconds(1))
            }
        case .done:
            await model.refreshPermissions()
        default:
            break
        }
    }

    private func go(_ change: @escaping () -> Void) {
        withAnimation(Motion.resolved(Motion.rise, reduceMotion: reduceMotion), change)
    }

    // MARK: Step

    private var stepContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 7) {
                Text(model.step.kicker)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.fg2)
                Text(model.step.title)
                    .font(Theme.Fonts.windowTitle)
                    .tracking(-0.3)
                    .foregroundStyle(Theme.fg1)
                    .accessibilityAddTraits(.isHeader)
                Text(model.body(for: model.step))
                    .font(Theme.Fonts.body)
                    .foregroundStyle(Theme.fg2)
                    .lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("onboarding.body")
            }
            rows
            if model.step == .done {
                OnboardingFlowLayout(spacing: 6) {
                    ForEach(OnboardingCopy.suggestions, id: \.self) { suggestion in
                        Text(suggestion)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Theme.fg1)
                            .padding(.horizontal, 11)
                            .frame(height: 28)
                            .background(Capsule().fill(Theme.accent.tint(8)))
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var rows: some View {
        VStack(alignment: .leading, spacing: SetupRowMetrics.rowSpacing) {
            switch model.step {
            case .welcome: welcomeRows
            case .gemini: keyRow
            case .folders: folderRows
            case .mac: permissionRows
            case .asks: asksRows
            case .shortcut:
                SetupHotkeyRow(shortcut: model.shortcut, tried: model.triedShortcut) {
                    onOpenSettings(.pane(.general))
                }
            case .done: EmptyView()
            }
        }
    }

    @ViewBuilder
    private var welcomeRows: some View {
        SetupInfoRow(icon: .list, tone: Theme.accent,
                     title: OnboardingCopy.welcomeStepsTitle, text: OnboardingCopy.welcomeStepsText)
        SetupInfoRow(icon: .shield, tone: Theme.warning,
                     title: OnboardingCopy.welcomeAsksTitle, text: OnboardingCopy.welcomeAsksText)
        if model.capabilities.receipts {
            SetupInfoRow(icon: .undo, tone: Theme.success,
                         title: OnboardingCopy.welcomeReceiptTitle, text: OnboardingCopy.welcomeReceiptText)
        } else {
            // STUB(T12): receipts aren't built for live tasks yet — BACKEND.md R5.
            SetupInfoRow(icon: .hand, tone: Theme.success,
                         title: OnboardingCopy.welcomeStopTitle, text: OnboardingCopy.welcomeStopText)
        }
    }

    private var keyRow: some View {
        SetupKeyRow(
            text: model.keyText,
            state: model.keyState,
            statusText: model.keyStatusText,
            canCheck: model.canCheckKey,
            onChange: { model.setKeyText($0) },
            onPaste: { model.paste() },
            onCheck: { Task { await model.checkKey() } }
        )
    }

    @ViewBuilder
    private var folderRows: some View {
        // STUB(T12): folder access has no IPC yet — BACKEND.md R10. The step shows what the
        // store reports, read-only, and never grants anything.
        switch model.folders.foldersState {
        case .loaded where model.folders.folders.isEmpty:
            SetupNoticeRow(text: OnboardingCopy.foldersEmpty)
        case .loaded:
            ForEach(model.folders.folders) { folder in
                SetupFolderRow(folder: folder)
            }
        case .unavailable, .failed:
            SetupNoticeRow(text: FoldersPane.unavailableText)
                .accessibilityIdentifier("onboarding.folders.unavailable")
        case .idle, .loading:
            SetupNoticeRow(text: OnboardingCopy.foldersLoading)
        }
    }

    @ViewBuilder
    private var permissionRows: some View {
        ForEach(MacPermission.allCases) { permission in
            SetupPermissionRow(permission: permission, state: model.state(of: permission)) {
                model.requestPermission(permission)
            }
            .animation(Motion.resolved(Motion.crossFade, reduceMotion: reduceMotion),
                       value: model.state(of: permission))
        }
    }

    @ViewBuilder
    private var asksRows: some View {
        ForEach(Risk.allCases, id: \.self) { risk in
            Button {
                model.demoRisk = risk
            } label: {
                SetupRiskRow(risk: risk, isSelected: model.demoRisk == risk)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Shows an example card below")
        }
        OnboardingAsksDemo(risk: model.demoRisk)
            .padding(.top, 8)
    }

    // MARK: Footer

    private var footer: some View {
        EqualButtonRow(
            [
                .init(id: "back", title: OnboardingCopy.back, role: .deny, isEnabled: model.canGoBack) {
                    go { model.back() }
                },
                .init(id: "next", title: model.nextLabel, isEnabled: !model.isGated,
                      help: model.isGated ? OnboardingCopy.checkKeyFirst : nil) {
                    advance()
                },
            ],
            height: Theme.Size.sheetButton,
            cornerRadius: Theme.Radius.button,
            font: Theme.Fonts.buttonLarge,
            spacing: 10,
            // Back / Continue is a navigation row, not a decision: it may take focus (C19).
            allowsKeyboardActivation: true
        )
        .padding(EdgeInsets(top: 14, leading: 36, bottom: 18, trailing: 36))
        .overlay(alignment: .top) {
            Rectangle().fill(Theme.glassStroke).frame(height: Theme.Size.hairline)
        }
    }

    private func advance() {
        if model.step == .done {
            onFinish()
            return
        }
        go { _ = model.advance() }
    }
}

// MARK: - Rail

struct OnboardingRail: View {
    let model: OnboardingModel
    let go: (@escaping () -> Void) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // The window's own traffic lights sit in this 46 pt band (no drawn stand-ins).
            Color.clear.frame(height: Theme.Size.setupTitleBar)
            HStack(spacing: 9) {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Theme.accent.tint(14))
                    .frame(width: 30, height: 30)
                    .overlay(Icon(.brain, size: 17).foregroundStyle(Theme.accent))
                    .background(RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .fill(Theme.accent.tint(7))
                        .padding(-4))
                Text("AI Agent")
                    .font(.system(size: 14, weight: .bold))
            }
            .padding(EdgeInsets(top: 4, leading: 18, bottom: 18, trailing: 18))
            .accessibilityElement(children: .combine)

            VStack(spacing: 2) {
                ForEach(OnboardingStep.allCases) { step in
                    railItem(step)
                }
            }
            .padding(.horizontal, 10)

            Spacer(minLength: 0)

            Text(OnboardingCopy.railFooter)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Theme.fg2)
                .lineSpacing(2.9)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 14)
                .padding(.horizontal, 18)
        }
        .frame(width: 210)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Theme.fg1.opacity(0.03))
        .overlay(alignment: .trailing) {
            Rectangle().fill(Theme.glassStroke).frame(width: Theme.Size.hairline)
        }
    }

    private func railItem(_ step: OnboardingStep) -> some View {
        let isCurrent = step == model.step
        let isPast = step.rawValue < model.step.rawValue
        let canVisit = model.canVisit(step)
        return Button {
            go { model.select(step) }
        } label: {
            HStack(spacing: 9) {
                ZStack {
                    if isPast {
                        Circle().fill(Theme.success)
                        Icon(.check, size: 10, weight: .semibold).foregroundStyle(Theme.onFill)
                    } else if isCurrent {
                        Circle().fill(Theme.accent)
                        Text("\(step.rawValue + 1)").foregroundStyle(Theme.onFill)
                    } else {
                        Circle().strokeBorder(Theme.fg3, lineWidth: 1)
                        Text("\(step.rawValue + 1)").foregroundStyle(Theme.fg2)
                    }
                }
                .font(.system(size: 9.5, weight: .bold))
                .frame(width: 18, height: 18)
                Text(step.nav)
                    .font(.system(size: 12.5, weight: isCurrent ? .semibold : .medium))
                    .foregroundStyle(canVisit ? Theme.fg1 : Theme.fg3)
                    .lineLimit(1)
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: 30, maxHeight: 30, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(isCurrent ? Theme.hoverBackground : Theme.clear))
            .contentShape(Rectangle())
        }
        // Label-only style: a locked step is drawn once, in `fg-3` (logic:139). `.plain` would
        // dim it a second time when disabled. `.disabled` stays for VoiceOver and clicks, and
        // `select()` also refuses a step that can't be visited.
        .buttonStyle(OnboardingRailButtonStyle())
        .disabled(!canVisit)
        .accessibilityLabel("Step \(step.rawValue + 1), \(step.nav)")
        .accessibilityValue(isCurrent ? "Current" : isPast ? "Done" : canVisit ? "" : "Locked until your key works")
        .accessibilityAddTraits(isCurrent ? [.isSelected] : [])
        .accessibilityIdentifier("onboarding.rail.\(step.nav)")
    }
}

/// Draws the rail item's label as is: no pressed or disabled dimming of its own.
private struct OnboardingRailButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
    }
}

// MARK: - How It Asks demo

/// A non-interactive example of T05's approval card for one risk. It never answers anything:
/// no hit testing, no key binding (Esc stays with Back), no focus, and VoiceOver reads it as
/// one example element.
struct OnboardingAsksDemo: View {
    let risk: Risk

    var body: some View {
        let request = Self.request(for: risk)
        VStack(alignment: .leading, spacing: 8) {
            Text(OnboardingCopy.asksExample)
                .font(Theme.Fonts.caption)
                .foregroundStyle(Theme.fg2)
            ApprovalCard(request: request, style: .bare) {
                EqualButtonRow(Self.decisions(for: request), height: 32, cornerRadius: 8,
                               font: Theme.Fonts.buttonLarge, spacing: 6,
                               allowsKeyboardActivation: false, escapeTriggersDeny: false)
            }
            .id(risk)
            .allowsHitTesting(false)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Example \(risk.rawValue)-risk approval card: \(request.title). \(OnboardingCopy.asksExample)")
        .accessibilityIdentifier("onboarding.asks.demo")
    }

    /// The buttons the real card would show for this request (Always Allow only when offered,
    /// C17). Their actions are empty; the row is not hit-testable.
    static func decisions(for request: ApprovalRequest) -> [EqualButtonRow.Item] {
        var items: [EqualButtonRow.Item] = [
            .init(id: "deny", title: "Deny", role: .deny) {},
            .init(id: "once", title: "Allow Once", icon: request.requiresOwnerAuth ? .fp : nil) {},
        ]
        if request.offersAlways {
            items.append(.init(id: "always", title: "Always Allow") {})
        }
        return items
    }

    /// Example requests (app copy, not task data): one per risk tier.
    static func request(for risk: Risk) -> ApprovalRequest {
        switch risk {
        case .low:
            return ApprovalRequest(
                id: "onboarding-example-low", risk: .low, tool: "Shell", icon: "terminal",
                title: "List the files in Downloads",
                sentence: "Run ls in ~/Downloads to see what’s there.",
                verbatim: "ls ~/Downloads", target: "~/Downloads",
                whatHappens: "Shows the file names. Nothing changes.",
                undo: .canUndo("Nothing changes, so there’s nothing to undo."),
                permission: "Shell, inside an allowed folder", why: "", askedBy: "",
                deadline: nil, offersAlways: true, requiresOwnerAuth: false)
        case .medium:
            return ApprovalRequest(
                id: "onboarding-example-medium", risk: .medium, tool: "Files", icon: "move",
                title: "Move 12 PDFs to Invoices",
                sentence: "Move 12 PDFs from Downloads into Documents/Invoices.",
                verbatim: "mv ~/Downloads/*.pdf ~/Documents/Invoices/",
                target: "~/Downloads → ~/Documents/Invoices",
                whatHappens: "The PDFs leave Downloads. Nothing is deleted or overwritten.",
                undo: .canUndo("Moving them back puts everything where it was."),
                permission: "Files, inside allowed folders", why: "", askedBy: "",
                deadline: nil, offersAlways: false, requiresOwnerAuth: false)
        case .high:
            return ApprovalRequest(
                id: "onboarding-example-high", risk: .high, tool: "Files", icon: "trash",
                title: "Move 3 items to the Trash",
                sentence: "Move 3 old drafts from Documents to the Trash.",
                verbatim: "Old draft.docx\nOld draft (1).docx\nUntitled.rtf",
                target: "~/Documents → Trash",
                whatHappens: "The 3 items leave Documents.",
                undo: .canUndo("Recoverable from the Trash until it is emptied."),
                permission: "Files, inside allowed folders", why: "", askedBy: "",
                deadline: nil, offersAlways: false, requiresOwnerAuth: true)
        }
    }
}

// MARK: - Shortcut try-it

/// Hears the real panel shortcut while setup is key. The Carbon hotkey normally consumes ⌘K
/// before the app sees it, so `Notification.Name.panelHotkeyPressed` (posted by the app's
/// hotkey handler, T13) is the main signal; this local monitor covers the case where the
/// Carbon registration failed and the app's own `HotKeyMonitor` path is in use. It never
/// consumes the event.
@MainActor
final class OnboardingKeyMonitor {
    private var monitor: Any?

    func start(_ onShortcut: @escaping @MainActor () -> Void) {
        stop()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if OnboardingShortcut.matchesPanelHotkey(keyCode: event.keyCode, modifiers: event.modifierFlags) {
                MainActor.assumeIsolated { onShortcut() }
            }
            return event
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}

// MARK: - Flow layout (suggestion chips wrap)

struct OnboardingFlowLayout: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let rows = arrange(subviews, width: width)
        let height = rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(0, rows.count - 1))
        let used = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width ?? used, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(subviews, width: bounds.width) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> [Row] {
        var rows: [Row] = []
        var current = Row()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let needed = current.indices.isEmpty ? size.width : current.width + spacing + size.width
            if needed > width, !current.indices.isEmpty {
                rows.append(current)
                current = Row()
            }
            current.width = current.indices.isEmpty ? size.width : current.width + spacing + size.width
            current.height = max(current.height, size.height)
            current.indices.append(index)
        }
        if !current.indices.isEmpty { rows.append(current) }
        return rows
    }
}
#endif
