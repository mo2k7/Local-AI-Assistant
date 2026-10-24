//
//  WithoutAskingPane.swift
//  AIAgentUI
//
//  Redesign (T11) Settings › Allowed Without Asking: the Always Allow rules saved from
//  approval cards (exact action + place, where it came from, usage), an inline editor,
//  and unused rules split out. "Edit in Settings" on an approval card lands here through
//  `SettingsDeepLink.rule(id)`: the window scrolls to the rule and pulses its outline
//  (stFlash 1.4 s × 2, T00 `.flashRing`).
//
//  Live, the rules are the shell allow store (`shell.allow_list` / `shell.allow_remove`
//  through `PermissionStore`). Rules are only ever added by the owner's "Always Allow" on a
//  card; nothing here adds or widens one (BACKEND.md R3). The backend can't re-add a removed
//  rule, so removing asks first instead of offering Undo.
//

import SwiftUI

/// Usage text and the "Not Used Recently" split. Pure, tested.
enum RuleUsage {
    /// A rule unused this long is split out (the design's "Not used in 31 days").
    static let staleAfterDays = 30

    static func isStale(_ rule: AlwaysAllowRule, now: Date = Date(), calendar: Calendar = .current) -> Bool {
        guard let lastUsed = rule.lastUsed else { return false }   // unknown: never guess "unused"
        return days(from: lastUsed, to: now, calendar: calendar) >= staleAfterDays
    }

    /// "Used 31 times · last today 10:41", "Not used in 31 days", or, while the backend
    /// doesn't record use (BACKEND.md R3), "Usage isn’t recorded yet".
    static func text(for rule: AlwaysAllowRule, now: Date = Date(), calendar: Calendar = .current,
                     locale: Locale = .current) -> String {
        guard let lastUsed = rule.lastUsed else {
            // STUB(T11): the allow store has no use count or last use — BACKEND.md R3.
            return rule.uses > 0 ? "Used \(times(rule.uses))" : "Usage isn’t recorded yet"
        }
        let days = days(from: lastUsed, to: now, calendar: calendar)
        if days >= staleAfterDays { return "Not used in \(days) days" }
        return "Used \(times(rule.uses)) · last \(when(lastUsed, now: now, calendar: calendar, locale: locale))"
    }

    static func times(_ count: Int) -> String { count == 1 ? "once" : "\(count) times" }

    static func when(_ date: Date, now: Date, calendar: Calendar, locale: Locale) -> String {
        if calendar.isDate(date, inSameDayAs: now) {
            return "today " + date.formatted(Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone).hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return "yesterday"
        }
        if days(from: date, to: now, calendar: calendar) < 7 {
            return date.formatted(Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone).weekday(.wide))
        }
        return date.formatted(Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone).month(.abbreviated).day())
    }

    static func days(from: Date, to: Date, calendar: Calendar) -> Int {
        let start = calendar.startOfDay(for: from)
        let end = calendar.startOfDay(for: to)
        return max(0, calendar.dateComponents([.day], from: start, to: end).day ?? 0)
    }
}

struct WithoutAskingPane: View {
    static let intro = "Saved when you choose Always Allow on an approval card. Each rule covers exactly that action in that place. Anything different asks again."

    let store: PermissionStore
    let capabilities: SettingsCapabilities
    let actions: SettingsActions
    var flashCounts: [AlwaysAllowRule.ID: Int] = [:]
    var now: Date = Date()
    var calendar: Calendar = .current

    @State private var editing: AlwaysAllowRule.ID?
    @ReducedMotion private var reduceMotion

    init(store: PermissionStore, capabilities: SettingsCapabilities, actions: SettingsActions,
         flashCounts: [AlwaysAllowRule.ID: Int] = [:], now: Date = Date(), calendar: Calendar = .current,
         editing: AlwaysAllowRule.ID? = nil) {
        self.store = store
        self.capabilities = capabilities
        self.actions = actions
        self.flashCounts = flashCounts
        self.now = now
        self.calendar = calendar
        _editing = State(initialValue: editing)
    }

    var body: some View {
        let active = store.rules.filter { !RuleUsage.isStale($0, now: now, calendar: calendar) }
        let stale = store.rules.filter { RuleUsage.isStale($0, now: now, calendar: calendar) }
        VStack(alignment: .leading, spacing: 18) {
            SettingsIntro(text: Self.intro)

            SettingsGroup(title: store.rulesState == .loaded ? "\(active.count) Active" : "Rules") {
                switch store.rulesState {
                case .loaded where active.isEmpty:
                    SettingsNoticeRow(text: "No rules yet.")
                case .loaded:
                    ruleRows(active)
                case .unavailable(let message), .failed(let message):
                    SettingsNoticeRow(text: message, icon: .info)
                case .idle, .loading:
                    SettingsNoticeRow(text: "Loading rules…")
                }
            }

            if store.rulesState == .loaded && !stale.isEmpty {
                SettingsGroup(title: "Not Used Recently", note: "Consider removing rules you no longer need.") {
                    ruleRows(stale)
                }
            }
        }
    }

    @ViewBuilder
    private func ruleRows(_ rules: [AlwaysAllowRule]) -> some View {
        ForEach(Array(rules.enumerated()), id: \.element.id) { index, rule in
            VStack(spacing: 0) {
                if index > 0 { SettingsRowDivider() }
                ruleRow(rule)
            }
            .flashRing(trigger: flashCounts[rule.id, default: 0], cornerRadius: Theme.Radius.group)
            .id(SettingsAnchor.rule(rule.id))
        }
    }

    private func ruleRow(_ rule: AlwaysAllowRule) -> some View {
        let isEditing = editing == rule.id
        let stale = RuleUsage.isStale(rule, now: now, calendar: calendar)
        return VStack(alignment: .leading, spacing: 0) {
            SettingsFormRow(
                icon: SettingsToolStyle.icon(rule.tool),
                iconColor: SettingsToolStyle.tile(rule.tool).color,
                label: rule.verb,
                mono: rule.target,
                sub: "\(rule.scope) · \(RuleUsage.text(for: rule, now: now, calendar: calendar))",
                subColor: stale ? Theme.ink(\.warning) : Theme.fg2
            ) {
                if !isEditing {
                    Button("Edit") { setEditing(rule.id) }
                        .buttonStyle(SettingsRowButtonStyle())
                        .accessibilityLabel("Edit rule \(rule.verb) \(rule.target)")
                }
            }
            if isEditing {
                editor(rule)
                    .transition(.riseIn())
            }
        }
        .accessibilityIdentifier("settings.rule.\(rule.target)")
    }

    private func setEditing(_ id: AlwaysAllowRule.ID?) {
        withAnimation(Motion.resolved(Motion.rise, reduceMotion: reduceMotion)) { editing = id }
    }

    // MARK: Editor

    private func editor(_ rule: AlwaysAllowRule) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 9) {
                GridRow {
                    editorLabel("Exactly")
                    Text(verbatim: "\(rule.verb) \(rule.target)")
                        .font(SettingsFonts.monoSmall)
                        .settingsLineHeight(1.45, size: 11.5)
                        .foregroundStyle(Theme.fg1)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.vertical, 6)
                        .padding(.horizontal, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.neutralFillSmall))
                }
                GridRow {
                    // Scope can't be changed: every scope edit widens a rule (BACKEND.md R3).
                    editorLabel("Where")
                    Text(verbatim: rule.scope)
                        .font(SettingsFonts.mono)
                        .foregroundStyle(Theme.fg1)
                }
                GridRow {
                    editorLabel("Came from")
                    Text(rule.origin)
                        .font(SettingsFonts.small)
                        .foregroundStyle(Theme.fg1)
                }
                GridRow {
                    editorLabel("Remove if unused")
                    VStack(alignment: .leading, spacing: 4) {
                        SegmentedPill(
                            selection: Binding(
                                get: { rule.removeIfUnused },
                                set: { setExpiry($0, for: rule) }
                            ),
                            segments: UnusedExpiry.allCases.map { expiry in
                                SegmentedPill<UnusedExpiry>.Segment(
                                    expiry,
                                    title: Self.title(expiry),
                                    isDisabled: !capabilities.canEditRuleExpiry,
                                    help: capabilities.canEditRuleExpiry ? nil : LivePermissionBackend.unavailableMessage
                                )
                            }
                        )
                        .fixedSize()
                        if !capabilities.canEditRuleExpiry {
                            // STUB(T11): no `rules.update` IPC — BACKEND.md R3.
                            Text(LivePermissionBackend.unavailableMessage)
                                .font(SettingsFonts.sub)
                                .foregroundStyle(Theme.fg2)
                        }
                    }
                }
            }
            .gridColumnAlignment(.leading)
            EqualButtonRow([
                .init(id: "remove", title: "Remove Rule") { confirmRemove(rule) },
                .init(id: "done", title: "Done") { setEditing(nil) },
            ], spacing: 8, allowsKeyboardActivation: true, escapeTriggersDeny: false)
        }
        .padding(EdgeInsets(top: 2, leading: 38, bottom: 12, trailing: 12))
    }

    private func editorLabel(_ text: String) -> some View {
        Text(text)
            .font(SettingsFonts.small)
            .foregroundStyle(Theme.fg2)
            .frame(width: 110, alignment: .leading)
    }

    static func title(_ expiry: UnusedExpiry) -> String {
        switch expiry {
        case .never: return "Never"
        case .days30: return "After 30 Days"
        case .days90: return "After 90 Days"
        }
    }

    // MARK: Changes

    private func setExpiry(_ expiry: UnusedExpiry, for rule: AlwaysAllowRule) {
        guard capabilities.canEditRuleExpiry else { return }
        Task { @MainActor in
            do {
                try await store.setRemoveIfUnused(expiry, for: rule)
            } catch {
                actions.toast(ToolPermissionsModel.message(for: error))
            }
        }
    }

    /// Removing is a tightening, but the backend can't put a rule back (no `rules.restore`,
    /// BACKEND.md R3), so it asks first instead of offering Undo.
    private func confirmRemove(_ rule: AlwaysAllowRule) {
        actions.confirm(Self.removeSheet(for: rule) {
            Task { @MainActor in
                do {
                    try await store.removeRule(rule)
                    setEditing(nil)
                    actions.toast("Rule removed. \(rule.verb) \(rule.target) will ask again.")
                } catch {
                    actions.toast(ToolPermissionsModel.message(for: error))
                }
            }
        })
    }

    static func removeSheet(for rule: AlwaysAllowRule, onConfirm: @escaping @MainActor () -> Void) -> SettingsSheetRequest {
        SettingsSheetRequest(
            icon: .trash,
            tone: Theme.warning,
            title: "Remove This Rule?",
            message: "“\(rule.verb) \(rule.target)” will ask again next time. Only a new Always Allow on an approval card can add it back.",
            confirmTitle: "Remove Rule",
            onConfirm: onConfirm
        )
    }
}

#if DEBUG
private struct WithoutAskingPanePreview: View {
    @State var store: PermissionStore
    var capabilities: SettingsCapabilities = .inMemory
    var editing: AlwaysAllowRule.ID?

    var body: some View {
        ScrollView {
            WithoutAskingPane(store: store, capabilities: capabilities, actions: .preview,
                              now: RedesignFixtures.today(12, 0), calendar: RedesignFixtures.calendar,
                              editing: editing)
                .frame(maxWidth: 620)
                .padding(EdgeInsets(top: 18, leading: 26, bottom: 30, trailing: 26))
        }
        .frame(width: 760, height: 660)
        .task { await store.reloadRules() }
        .redesignPreviewCanvas()
    }
}

#Preview("Without Asking · Light") {
    WithoutAskingPanePreview(store: RedesignFixtures.permissionStore()).preferredColorScheme(.light)
}
#Preview("Without Asking · Dark") {
    WithoutAskingPanePreview(store: RedesignFixtures.permissionStore()).preferredColorScheme(.dark)
}
#Preview("Without Asking · Reduce Motion") {
    WithoutAskingPanePreview(store: RedesignFixtures.permissionStore()).forceReducedMotion()
}
#Preview("Without Asking · Editing") {
    WithoutAskingPanePreview(store: RedesignFixtures.permissionStore(),
                             editing: RedesignFixtures.alwaysAllowRules[1].id).preferredColorScheme(.light)
}
#Preview("Without Asking · Editing (live, expiry unavailable)") {
    WithoutAskingPanePreview(store: RedesignFixtures.permissionStore(), capabilities: .live,
                             editing: RedesignFixtures.alwaysAllowRules[1].id).preferredColorScheme(.dark)
}
#Preview("Without Asking · Empty") {
    WithoutAskingPanePreview(store: PermissionStore(backend: InMemoryPermissionBackend())).preferredColorScheme(.light)
}
#endif
