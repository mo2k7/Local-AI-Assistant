//
//  SettingsWindowView.swift
//  AIAgentUI
//
//  Redesign (T11) Settings 1a "By setting type": an inline settings panel. Sidebar
//  (General, Model | Permissions: Tool Permissions, Without Asking, Folders | Privacy),
//  a 52 pt title bar with back / forward and the pane title, and the pane in a 620 pt
//  column (reference/Settings.anatomy.md).
//
//  `SettingsRootView` is the live entry: it builds `PermissionStore` over
//  `LivePermissionBackend` and is hosted by `InlineSettingsView` in the task surface.
//  `SettingsWindowView` takes its store injected so
//  Previews and tests can use `InMemoryPermissionBackend`.
//

import SwiftUI

// MARK: - Capabilities

/// What the running backend lets Settings change. Live values are honest: anything without
/// IPC is shown as unavailable rather than faked (BACKEND.md R3, R10).
struct SettingsCapabilities: Equatable, Sendable {
    /// R3 `rules.update`: change "Remove if unused" on a rule.
    var canEditRuleExpiry: Bool
    /// R10 `folders.add`: pick a folder to add.
    var canAddFolders: Bool

    // STUB(T11): no `rules.update` (BACKEND.md R3) or `folders.*` (BACKEND.md R10) IPC yet.
    static let live = SettingsCapabilities(canEditRuleExpiry: false, canAddFolders: false)

    #if DEBUG
    /// Previews and tests over `InMemoryPermissionBackend`.
    static let inMemory = SettingsCapabilities(canEditRuleExpiry: true, canAddFolders: true)
    #endif
}

// MARK: - Sheet and actions passed to panes

/// A confirm sheet (T00 `Sheet`): two equal buttons, no default, Esc = Cancel.
struct SettingsSheetRequest: Identifiable {
    let id = UUID()
    var icon: IconKey
    var tone: Color
    var title: String
    var message: String
    var footnote: String?
    var cancelTitle: String = "Cancel"
    var confirmTitle: String
    var confirmIcon: IconKey?
    var onConfirm: @MainActor () -> Void
    var onCancel: (@MainActor () -> Void)?

    /// The Touch ID sheet that comes before any loosening.
    static func touchID(message: String, onConfirm: @escaping @MainActor () -> Void,
                        onCancel: (@MainActor () -> Void)? = nil) -> SettingsSheetRequest {
        SettingsSheetRequest(
            icon: .fp, tone: Theme.danger, title: "Touch ID Required", message: message,
            footnote: "Or press Touch ID on your keyboard", confirmTitle: "Use Touch ID",
            confirmIcon: .fp, onConfirm: onConfirm, onCancel: onCancel)
    }
}

/// What a pane can ask the window to do.
struct SettingsActions {
    let toast: @MainActor (String) -> Void
    let confirm: @MainActor (SettingsSheetRequest) -> Void
    let openSudoSetup: @MainActor () -> Void
    let dismiss: (@MainActor () -> Void)?

    #if DEBUG
    static let preview = SettingsActions(toast: { _ in }, confirm: { _ in }, openSudoSetup: {}, dismiss: nil)
    #endif
}

// MARK: - Live root

/// Live content for `InlineSettingsView`. Pass a deep link to land on a rule or a tool.
struct SettingsRootView: View {
    @ObservedObject var appState: AppState
    @Binding var deepLink: SettingsDeepLink?
    var initialPane: SettingsPane
    var onDone: (@MainActor () -> Void)?

    @State private var permissions: PermissionStore
    @State private var toolModel: ToolPermissionsModel

    init(
        appState: AppState,
        deepLink: Binding<SettingsDeepLink?> = .constant(nil),
        initialPane: SettingsPane = .general,
        onDone: (@MainActor () -> Void)? = nil
    ) {
        self.appState = appState
        self._deepLink = deepLink
        self.initialPane = initialPane
        self.onDone = onDone
        let store = PermissionStore(backend: LivePermissionBackend(shell: appState.shellAllowListService))
        _permissions = State(initialValue: store)
        _toolModel = State(initialValue: ToolPermissionsModel(store: store, gate: TouchIDGateModel()))
    }

    var body: some View {
        SettingsWindowView(
            appState: appState,
            permissions: permissions,
            toolModel: toolModel,
            capabilities: .live,
            deepLink: $deepLink,
            initialPane: initialPane,
            onDone: onDone
        )
    }
}

// MARK: - Window

struct SettingsWindowView: View {
    static let idealSize = CGSize(width: 980, height: 660)
    static let sidebarWidth: CGFloat = 220
    static let compactSidebarWidth: CGFloat = 52
    /// Below this width the sidebar shows tiles only (the panel overlay is ~400 pt wide).
    static let compactThreshold: CGFloat = 700

    @ObservedObject var appState: AppState
    let permissions: PermissionStore
    let toolModel: ToolPermissionsModel
    var capabilities: SettingsCapabilities
    @Binding var deepLink: SettingsDeepLink?
    var onDone: (@MainActor () -> Void)?

    @State private var history: SettingsHistory
    @State private var navQuery = ""
    @FocusState private var searchFocused: Bool
    @State private var toast: ToastItem?
    @State private var sheet: SettingsSheetRequest?
    @State private var showSudoSetup = false
    @State private var scrollRequest: ScrollRequest?
    @State private var pendingFlashRule: AlwaysAllowRule.ID?
    @State private var flashCounts: [AlwaysAllowRule.ID: Int] = [:]
    @ReducedMotion private var reduceMotion

    private struct ScrollRequest: Equatable {
        let id = UUID()
        let target: String
    }

    init(
        appState: AppState,
        permissions: PermissionStore,
        toolModel: ToolPermissionsModel,
        capabilities: SettingsCapabilities,
        deepLink: Binding<SettingsDeepLink?> = .constant(nil),
        initialPane: SettingsPane = .general,
        onDone: (@MainActor () -> Void)? = nil
    ) {
        self.appState = appState
        self.permissions = permissions
        self.toolModel = toolModel
        self.capabilities = capabilities
        self._deepLink = deepLink
        self.onDone = onDone
        _history = State(initialValue: SettingsHistory(deepLink.wrappedValue?.pane ?? initialPane))
    }

    var body: some View {
        GeometryReader { geometry in
            let compact = geometry.size.width < Self.compactThreshold
            HStack(spacing: 0) {
                sidebar(compact: compact)
                    .frame(width: compact ? Self.compactSidebarWidth : Self.sidebarWidth)
                Rectangle()
                    .fill(Theme.glassStroke)
                    .frame(width: Theme.Size.hairline)
                content(compact: compact)
                    .environment(\.settingsStackedControls,
                                 compact && geometry.size.width - Self.compactSidebarWidth < 420)
            }
        }
        .frame(minWidth: 360, idealWidth: Self.idealSize.width, minHeight: 420, idealHeight: Self.idealSize.height)
        .background(windowBackground)
        .foregroundStyle(Theme.fg1)
        .toast($toast)
        .redesignSheet(isPresented: sheet != nil) {
            if let sheet {
                Sheet(
                    icon: sheet.icon,
                    tone: sheet.tone,
                    title: sheet.title,
                    body: sheet.message,
                    footnote: sheet.footnote,
                    cancel: .init(sheet.cancelTitle) { dismissSheet(confirmed: false) },
                    confirm: .init(sheet.confirmTitle, icon: sheet.confirmIcon) { dismissSheet(confirmed: true) }
                )
            }
        }
        #if os(macOS)
        .redesignSheet(isPresented: showSudoSetup) {
            SudoTouchIDSetupSheet(
                onDismiss: { showSudoSetup = false },
                onDontShowAgain: { appState.sudoSetupPolicy.dontShowAgain() }
            )
            .background(RoundedRectangle(cornerRadius: Theme.Radius.sheet, style: .continuous).fill(Theme.inputBackground))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.sheet, style: .continuous)
                .strokeBorder(Theme.depthFloatingStroke, lineWidth: Theme.Size.hairline))
            .themeShadow(.floating)
        }
        #endif
        .task { await permissions.refresh() }
        .onChange(of: deepLink, initial: true) { _, link in
            guard let link else { return }
            open(link)
            deepLink = nil
        }
        .onChange(of: permissions.rules) { _, _ in flashPendingRuleIfLoaded() }
    }

    // MARK: Actions

    private var actions: SettingsActions {
        SettingsActions(
            toast: { text in
                withAnimation(Motion.resolved(Motion.rise, reduceMotion: reduceMotion)) {
                    toast = ToastItem(text: text)
                }
            },
            confirm: { request in
                withAnimation(Motion.resolved(Motion.pop, reduceMotion: reduceMotion)) { sheet = request }
            },
            openSudoSetup: { showSudoSetup = true },
            dismiss: onDone
        )
    }

    private func dismissSheet(confirmed: Bool) {
        guard let current = sheet else { return }
        withAnimation(Motion.resolved(Motion.pop, reduceMotion: reduceMotion)) { sheet = nil }
        if confirmed { current.onConfirm() } else { current.onCancel?() }
    }

    private func go(_ pane: SettingsPane, target: String = SettingsAnchor.top) {
        withAnimation(reduceMotion ? nil : .easeOut(duration: Motion.fastDuration)) {
            history.go(pane)
        }
        finishNavigation(target: target)
    }

    private func finishNavigation(target: String = SettingsAnchor.top) {
        navQuery = ""
        searchFocused = false
        pendingFlashRule = nil
        scrollRequest = ScrollRequest(target: target)
    }

    /// Opens the pane a deep link names, scrolls to its target and, for a rule, pulses it.
    func open(_ link: SettingsDeepLink) {
        go(link.pane, target: link.scrollTarget ?? SettingsAnchor.top)
        if case .rule(let id) = link {
            pendingFlashRule = id
            flashPendingRuleIfLoaded()
        }
    }

    private func flashPendingRuleIfLoaded() {
        guard let id = pendingFlashRule, permissions.rules.contains(where: { $0.id == id }) else { return }
        pendingFlashRule = nil
        scrollRequest = ScrollRequest(target: SettingsAnchor.rule(id))
        flashCounts[id, default: 0] += 1
    }

    // MARK: Background

    private var windowBackground: some View {
        ZStack {
            Rectangle().fill(.ultraThinMaterial)
            LinearGradient(
                stops: [.init(color: Theme.glassHighlight, location: 0), .init(color: Theme.clear, location: 0.5)],
                startPoint: .topLeading, endPoint: .bottomTrailing)
        }
        .ignoresSafeArea()
    }

    // MARK: Sidebar

    private func sidebar(compact: Bool) -> some View {
        VStack(spacing: 0) {
            // 52 pt title-bar band (the window's own traffic lights sit here).
            Color.clear.frame(height: Theme.Size.windowTitleBar)
            if !compact {
                sidebarSearch
                    .padding(EdgeInsets(top: 0, leading: 10, bottom: 8, trailing: 10))
            }
            ScrollView {
                if !compact && isSearching {
                    searchResults
                        .padding(.horizontal, 10)
                } else {
                    navigationGroups(compact: compact)
                }
            }
        }
        .background(Theme.fg1.opacity(0.03))
    }

    private func navigationGroups(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(SettingsPane.sidebarGroups.enumerated()), id: \.offset) { _, group in
                VStack(alignment: .leading, spacing: 1) {
                    if let title = group.title, !compact {
                        Text(title)
                            .font(SettingsFonts.groupTitle)
                            .foregroundStyle(Theme.fg2)
                            .padding(EdgeInsets(top: 8, leading: 8, bottom: 6, trailing: 8))
                            .accessibilityAddTraits(.isHeader)
                    }
                    ForEach(group.panes) { pane in
                        sidebarItem(pane, compact: compact)
                    }
                }
            }
        }
        .padding(EdgeInsets(top: 2, leading: compact ? 8 : 10, bottom: 12, trailing: compact ? 8 : 10))
    }

    private var isSearching: Bool { navQuery.contains { !$0.isWhitespace } }

    private var matches: [SettingsSearchResult] {
        SettingsSearchResult.matches(navQuery, actions: permissions.catalog)
    }

    private var sidebarSearch: some View {
        HStack(spacing: 7) {
            Button {
                searchFocused = true
            } label: {
                Icon(.search, size: 13)
                    .foregroundStyle(Theme.fg2)
            }
            .buttonStyle(.plain)
            .keyboardShortcut("f", modifiers: .command)
            .disabled(sheet != nil || showSudoSetup)
            .help("Search Settings (⌘F)")
            .accessibilityLabel("Find in settings")

            TextField("Search settings", text: $navQuery)
                .textFieldStyle(.plain)
                .font(SettingsFonts.intro)
                .foregroundStyle(Theme.fg1)
                .focused($searchFocused)
                .accessibilityLabel("Search settings")
                .accessibilityIdentifier("settings.search")
                .onSubmit {
                    guard sheet == nil, !showSudoSetup, let first = matches.first else { return }
                    go(first.pane, target: first.anchor)
                }
            if !navQuery.isEmpty {
                Button {
                    navQuery = ""
                    searchFocused = true
                } label: {
                    Icon(.x, size: 11).foregroundStyle(Theme.fg2)
                }
                .buttonStyle(.plain)
                .keyboardShortcut(sheet == nil && !showSudoSetup ? .cancelAction : nil)
                .help("Clear search")
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 9)
        .frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.neutralFillSmall))
    }

    private var searchResults: some View {
        let results = matches
        return VStack(alignment: .leading, spacing: 2) {
            if results.isEmpty {
                Text("No matching settings")
                    .font(SettingsFonts.label)
                    .foregroundStyle(Theme.fg2)
                    .padding(8)
                    .accessibilityIdentifier("settings.search.empty")
            }
            ForEach(results) { result in
                Button {
                    go(result.pane, target: result.anchor)
                } label: {
                    HStack(spacing: 9) {
                        SettingsTileView(icon: result.pane.icon, tile: result.pane.tile)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(result.title)
                                .font(SettingsFonts.label)
                                .foregroundStyle(Theme.fg1)
                            if result.anchor != SettingsAnchor.top {
                                Text(result.pane.label)
                                    .font(SettingsFonts.sub)
                                    .foregroundStyle(Theme.fg2)
                            }
                        }
                        .multilineTextAlignment(.leading)
                    }
                    .padding(.vertical, 5)
                    .padding(.horizontal, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("settings.search.\(result.id)")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func badge(for pane: SettingsPane) -> String? {
        switch pane {
        case .withoutAsking:
            return permissions.rulesState == .loaded ? String(permissions.rules.count) : nil
        case .folders:
            return permissions.foldersState == .loaded ? String(permissions.folders.count) : nil
        default:
            return nil
        }
    }

    private func sidebarItem(_ pane: SettingsPane, compact: Bool) -> some View {
        let selected = history.current == pane
        let badge = badge(for: pane)
        return Button {
            go(pane)
        } label: {
            HStack(spacing: 9) {
                SettingsTileView(icon: pane.icon, tile: pane.tile)
                if !compact {
                    Text(pane.label)
                        .font(SettingsFonts.label)
                        .foregroundStyle(Theme.fg1)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let badge {
                        Text(badge)
                            .font(SettingsFonts.sub)
                            .foregroundStyle(Theme.fg2)
                    }
                }
            }
            .padding(.horizontal, compact ? 0 : 8)
            .frame(maxWidth: .infinity, alignment: compact ? .center : .leading)
            .frame(height: 30)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(selected ? Theme.hoverBackground : Theme.clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(pane.label)
        .accessibilityLabel(badge.map { "\(pane.label), \($0)" } ?? pane.label)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("settings.pane.\(pane.rawValue)")
    }

    // MARK: Content

    private func content(compact: Bool) -> some View {
        VStack(spacing: 0) {
            titleBar
            if compact {
                sidebarSearch
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
            }
            Rectangle()
                .fill(Theme.glassStroke)
                .frame(height: Theme.Size.hairline)
            ScrollViewReader { proxy in
                ScrollView {
                    // spacing 0: the zero-height scroll anchor must not add a gap above the
                    // pane (anatomy:65, padding 18 then the first block).
                    VStack(alignment: .leading, spacing: 0) {
                        Color.clear.frame(height: 0).id(SettingsAnchor.top)
                        pane(history.current)
                    }
                    .frame(maxWidth: 620)
                    .frame(maxWidth: .infinity)
                    .padding(EdgeInsets(top: 18, leading: compact ? 16 : 26, bottom: 30, trailing: compact ? 16 : 26))
                    .id(history.current)
                    .transition(.opacity)
                }
                .onChange(of: scrollRequest) { _, request in
                    guard let request else { return }
                    Task { @MainActor in
                        // Let the pane lay out before scrolling to a row in it.
                        await Task.yield()
                        guard request == scrollRequest else { return }
                        withAnimation(reduceMotion ? nil : Motion.rise) {
                            proxy.scrollTo(request.target, anchor: request.target.hasPrefix("settings.rule.") ? .center : .top)
                        }
                    }
                }
            }
            .opacity(compact && isSearching ? 0 : 1)
            .disabled(compact && isSearching)
            .allowsHitTesting(!compact || !isSearching)
            .accessibilityHidden(compact && isSearching)
            .overlay {
                if compact && isSearching {
                    ScrollView {
                        searchResults.padding(.horizontal, 8)
                    }
                }
            }
        }
    }

    private var titleBar: some View {
        HStack(spacing: 10) {
            chevron(.chevL, label: "Back", enabled: history.canGoBack) {
                withAnimation(reduceMotion ? nil : .easeOut(duration: Motion.fastDuration)) { history.goBack() }
                finishNavigation()
            }
            chevron(.chevR, label: "Forward", enabled: history.canGoForward) {
                withAnimation(reduceMotion ? nil : .easeOut(duration: Motion.fastDuration)) { history.goForward() }
                finishNavigation()
            }
            Text(history.current.title)
                .font(SettingsFonts.paneTitle)
                .foregroundStyle(Theme.fg1)
                .lineLimit(1)
                .padding(.leading, 4)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            if let onDone {
                Button("Done") { onDone() }
                    .buttonStyle(SettingsRowButtonStyle())
                    .keyboardShortcut(navQuery.isEmpty && sheet == nil && !showSudoSetup ? .cancelAction : nil)
                    .accessibilityIdentifier("settings.done")
            }
        }
        .padding(.horizontal, 20)
        .frame(height: Theme.Size.windowTitleBar)
    }

    private func chevron(_ icon: IconKey, label: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Icon(icon, size: 15, weight: .medium)
                .foregroundStyle(enabled ? Theme.fg2 : Theme.fg3)
                .frame(width: 15, height: 22)   // chevL / chevR 15 (logic:290)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(label)
    }

    @ViewBuilder
    private func pane(_ pane: SettingsPane) -> some View {
        switch pane {
        case .general:
            GeneralSettingsPane(appState: appState, actions: actions)
        case .model:
            ModelSettingsPane(appState: appState, actions: actions)
        case .toolPermissions:
            ToolPermissionsPane(model: toolModel, actions: actions)
        case .withoutAsking:
            WithoutAskingPane(store: permissions, capabilities: capabilities, actions: actions, flashCounts: flashCounts)
        case .folders:
            FoldersPane(store: permissions, gate: toolModel.gate, capabilities: capabilities, actions: actions)
        case .agentEnvironment:
            #if os(macOS)
            AgentEnvironmentPane()
            #else
            EmptyView()
            #endif
        case .privacy:
            PrivacySettingsPane(appState: appState, actions: actions)
        }
    }
}

#if DEBUG
@MainActor
private final class PreviewWindowAuthenticator: ApprovalOwnerAuthenticating {
    func authenticate(reason: String, completion: @escaping @MainActor (Bool) -> Void) { completion(true) }
    func cancel() {}
}

/// The whole window over the in-memory backend (General, Model and Privacy read `AppState.shared`).
private struct SettingsWindowPreview: View {
    var pane: SettingsPane = .toolPermissions
    var link: SettingsDeepLink?
    var size = SettingsWindowView.idealSize
    @State private var store = RedesignFixtures.permissionStore()

    var body: some View {
        SettingsWindowView(
            appState: .shared,
            permissions: store,
            toolModel: ToolPermissionsModel(store: store, gate: TouchIDGateModel(authenticator: PreviewWindowAuthenticator())),
            capabilities: .inMemory,
            deepLink: .constant(link),
            initialPane: pane
        )
        .frame(width: size.width, height: size.height)
    }
}

#Preview("Settings · Tool Permissions · Light") { SettingsWindowPreview().preferredColorScheme(.light) }
#Preview("Settings · Tool Permissions · Dark") { SettingsWindowPreview().preferredColorScheme(.dark) }
#Preview("Settings · Reduce Motion") { SettingsWindowPreview().forceReducedMotion() }
#Preview("Settings · From an Approval Card") {
    SettingsWindowPreview(pane: .general, link: .rule(RedesignFixtures.alwaysAllowRules[1].id))
        .preferredColorScheme(.light)
}
#Preview("Settings · Privacy") { SettingsWindowPreview(pane: .privacy).preferredColorScheme(.light) }
#Preview("Settings · Panel overlay (compact)") {
    SettingsWindowPreview(pane: .general, size: CGSize(width: 400, height: 600)).preferredColorScheme(.light)
}
#endif
