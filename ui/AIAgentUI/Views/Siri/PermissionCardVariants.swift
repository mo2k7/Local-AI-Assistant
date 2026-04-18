//
//  PermissionCardVariants.swift
//  AIAgentUI
//
//  Tier-specific sub-views used by `PermissionCard`.  Wave 3b Agent K,
//  design-system pass Agent Y (2026-04-17).
//
//  Layouts from spec §5.9
//  (`docs/superpowers/specs/2026-04-16-siri-intents-design.md`).
//
//  ### Copy contract
//
//  - `purpose` and `consequence` are rendered **verbatim** — never
//    truncated or re-formatted.  They are the user's explicit contract.
//  - Action-button text comes from `IntentCopy.actionButton(...)` so
//    the card shows an action verb (e.g. "Delete 3 files") rather than
//    a generic "Allow".
//
//  ### Design-system pass notes
//
//  - All hand-rolled `Color.red/.orange/.blue` references now flow
//    through `BlueTheme` semantic tokens (`Color.danger`,
//    `Color.warning`, `Color.primaryBlue`, `Color.textSecondary`, …).
//  - T2/T3/T4 use a `StatusPill`-style tinted capsule around the action
//    verb in the header instead of the previous flat `Text(reason.action)`.
//  - T4's two-tap arming now animates the destructive-button background
//    (0.25s spring) so the "armed" state is unmistakable.
//

#if os(iOS)

import SwiftUI
import AIAgentCore

// MARK: - Resource helper

/// Resolves the user-facing resource label.
///
/// When the card is fed from `PermissionReasonBridge` (which does not
/// carry a `ResourceIdentifier`), the label falls back to the reason's
/// tool name so the user still gets context.
fileprivate func resourceLabel(
    for resource: ResourceIdentifier?,
    tool: String
) -> String {
    if let resource { return resource.displayString }
    return tool
}

/// StatusPill-style tinted action verb capsule.  Kept local because
/// the action verb comes from `IntentCopy.actionButton(...)`, which is
/// tier-specific and doesn't map cleanly to `StatusPillKind`.
@available(iOS 17.0, *)
fileprivate struct PermissionActionPill: View {
    let verb: String
    let tint: Color

    var body: some View {
        Text(verb)
            .font(.caption2.weight(.semibold))
            .foregroundColor(tint)
            .padding(.horizontal, 10)
            .padding(.vertical, 3)
            .background(
                Capsule().fill(tint.opacity(0.14))
            )
            .overlay(
                Capsule().stroke(tint.opacity(0.30), lineWidth: 0.5)
            )
    }
}

// MARK: - T1 banner

@available(iOS 17.0, *)
struct T1Banner: View {
    let reason: any PermissionReasonProtocol
    let resource: ResourceIdentifier?
    let onAutoApprove: () -> Void

    @State private var remaining: Int = 3

    private let autoApproveDelay: Double = 3.0
    private let tickInterval: TimeInterval = 1.0

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "info.circle")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color.primaryBlue)

            Text("\(reason.action) \(resourceLabel(for: resource, tool: reason.tool))")
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(.textPrimary)
                .lineLimit(1)

            Spacer(minLength: 8)

            if remaining > 0 {
                Text("\(remaining)s")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundColor(.textSecondary)
                    .frame(minWidth: 22, alignment: .trailing)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: ThemeConstants.cornerRadiusSmall, style: .continuous)
                .fill(Color.primaryBlue.opacity(0.08))
        )
        .overlay(
            RoundedRectangle(cornerRadius: ThemeConstants.cornerRadiusSmall, style: .continuous)
                .stroke(Color.primaryBlue.opacity(0.22), lineWidth: 0.5)
        )
        .task {
            await countdown()
        }
    }

    private func countdown() async {
        for step in stride(from: Int(autoApproveDelay), through: 1, by: -1) {
            remaining = step
            try? await Task.sleep(nanoseconds: UInt64(tickInterval * 1_000_000_000))
            if Task.isCancelled { return }
        }
        remaining = 0
        onAutoApprove()
    }
}

// MARK: - T2 card

@available(iOS 17.0, *)
struct T2Card: View {
    let reason: any PermissionReasonProtocol
    let resource: ResourceIdentifier?
    let itemCount: Int?
    let onAllow: (GrantScope) -> Void
    let onDeny: () -> Void

    @State private var selectedScope: GrantScope = .single

    private let scopeChoices: [GrantScope] = [.single, .session, .remember, .resource]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Title
            HStack(spacing: 8) {
                Text("AI Agent wants to")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.textSecondary)
                Spacer(minLength: 0)
                PermissionActionPill(verb: actionButtonLabel, tint: Color.primaryBlue)
            }

            // Icon + action + resource
            HStack(spacing: 10) {
                Image(systemName: toolIcon(for: reason.tool))
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Color.primaryBlue)

                VStack(alignment: .leading, spacing: 2) {
                    Text(reason.action)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(.textPrimary)
                    Text(resourceLabel(for: resource, tool: reason.tool))
                        .font(.system(size: 13))
                        .foregroundColor(.textSecondary)
                        .lineLimit(2)
                }
            }

            Divider().opacity(0.4)

            // Why (verbatim LLM prose)
            reasonRow(eyebrow: "Why", body: reason.purpose)

            // If denied
            reasonRow(eyebrow: "If denied", body: reason.consequence)

            // Actions
            HStack(spacing: 10) {
                Button {
                    onAllow(selectedScope)
                } label: {
                    Text(actionButtonLabel)
                        .font(.system(size: 14, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.borderedProminent)
                .tint(Color.primaryBlue)
                .accessibilityIdentifier("permissionCard.actionButton")

                Button(role: .cancel) {
                    onDeny()
                } label: {
                    Text("Deny")
                        .font(.system(size: 14, weight: .medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("permissionCard.denyButton")
            }
            .padding(.top, 4)

            // Scope picker (T2 only)
            HStack(spacing: 8) {
                Text("Scope")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.textSecondary)
                Picker("Scope", selection: $selectedScope) {
                    ForEach(scopeChoices, id: \.self) { scope in
                        Text(scope.displayName).tag(scope)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .tint(Color.primaryBlue)
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: ThemeConstants.cornerRadiusMedium, style: .continuous)
                .fill(Color.primaryBlue.opacity(0.06))
        )
        .overlay(
            RoundedRectangle(cornerRadius: ThemeConstants.cornerRadiusMedium, style: .continuous)
                .stroke(Color.primaryBlue.opacity(0.25), lineWidth: 0.5)
        )
    }

    private var actionButtonLabel: String {
        let label = IntentCopy.actionButton(
            tool: reason.tool,
            action: reason.action,
            tier: reason.tier.rawValue,
            itemCount: itemCount
        )
        return label.isEmpty ? (reason.action.isEmpty ? "Allow" : reason.action) : label
    }
}

// MARK: - T3 warning card

@available(iOS 17.0, *)
struct T3WarningCard: View {
    let reason: any PermissionReasonProtocol
    let resource: ResourceIdentifier?
    let itemCount: Int?
    let onAllow: () -> Void
    let onDeny: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Header — warning icon + tinted action-verb pill
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(Color.danger)
                Text("AI Agent wants to")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(Color.danger)
                Spacer(minLength: 0)
                PermissionActionPill(verb: actionButtonLabel, tint: Color.danger)
            }

            // Action + resource (bold danger)
            Text("\(reason.action) \(resourceLabel(for: resource, tool: reason.tool))")
                .font(.system(size: 17, weight: .bold))
                .foregroundColor(Color.danger)
                .fixedSize(horizontal: false, vertical: true)

            Divider().opacity(0.3)

            // Why (verbatim)
            reasonRow(eyebrow: "Why", body: reason.purpose)

            // If denied (verbatim)
            reasonRow(eyebrow: "If denied", body: reason.consequence)

            // Actions — destructive action-verb button
            HStack(spacing: 10) {
                Button(role: .destructive) {
                    onAllow()
                } label: {
                    Text(actionButtonLabel)
                        .font(.system(size: 14, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.borderedProminent)
                .tint(Color.danger)
                .accessibilityIdentifier("permissionCard.actionButton")

                Button(role: .cancel) {
                    onDeny()
                } label: {
                    Text("Deny")
                        .font(.system(size: 14, weight: .medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("permissionCard.denyButton")
            }
            .padding(.top, 4)
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: ThemeConstants.cornerRadiusMedium, style: .continuous)
                .fill(Color.danger.opacity(0.08))
        )
        .overlay(
            RoundedRectangle(cornerRadius: ThemeConstants.cornerRadiusMedium, style: .continuous)
                .stroke(Color.danger.opacity(0.45), lineWidth: 1.0)
        )
    }

    private var actionButtonLabel: String {
        let label = IntentCopy.actionButton(
            tool: reason.tool,
            action: reason.action,
            tier: reason.tier.rawValue,
            itemCount: itemCount
        )
        return label.isEmpty ? (reason.action.isEmpty ? "Continue" : reason.action) : label
    }
}

// MARK: - T4 critical overlay

@available(iOS 17.0, *)
struct T4CriticalOverlay: View {
    let reason: any PermissionReasonProtocol
    let resource: ResourceIdentifier?
    let itemCount: Int?
    let affectedPaths: [String]
    let onConfirm: () -> Void
    let onDeny: () -> Void

    /// Two-tap arming state.  First tap switches to `.armed`; second tap
    /// on the same "Yes" button calls `onConfirm`.
    @State private var armed: Bool = false
    @State private var armedExpiry: Date? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Arming window — after this many seconds the arm resets so an
    /// abandoned card doesn't leave the button loaded.
    private let armingWindow: TimeInterval = 4.0

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Header — double warning + tinted action-verb pill
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(Color.danger)
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(Color.danger)
                Text("AI Agent wants to")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(Color.danger)
                Spacer(minLength: 0)
                PermissionActionPill(verb: actionButtonLabel, tint: Color.danger)
            }

            // Action headline — large, danger
            Text(headline)
                .font(.system(size: 20, weight: .heavy))
                .foregroundColor(Color.danger)
                .fixedSize(horizontal: false, vertical: true)

            // Affected paths list (T4 only)
            if !affectedPaths.isEmpty {
                affectedPathsSection
            }

            // Why (verbatim)
            reasonRow(eyebrow: "Why", body: reason.purpose)

            // If denied (verbatim)
            reasonRow(eyebrow: "If denied", body: reason.consequence)

            // Two-tap action — animated background on arm
            HStack(spacing: 10) {
                Button(role: .destructive) {
                    handleConfirmTap()
                } label: {
                    Text(confirmLabel)
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(
                            RoundedRectangle(cornerRadius: ThemeConstants.cornerRadiusSmall, style: .continuous)
                                .fill(armed ? Color.danger : Color.danger.opacity(0.82))
                        )
                        .overlay(
                            // Pulse ring appears when armed to reinforce
                            // the "one more tap commits" state.
                            RoundedRectangle(cornerRadius: ThemeConstants.cornerRadiusSmall, style: .continuous)
                                .stroke(Color.danger.opacity(armed ? 0.9 : 0), lineWidth: armed ? 2 : 0)
                        )
                        .scaleEffect(armed && !reduceMotion ? 1.02 : 1.0)
                        .animation(
                            reduceMotion ? nil : AnimationConstants.snappy,
                            value: armed
                        )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("permissionCard.actionButton")

                Button(role: .cancel) {
                    onDeny()
                } label: {
                    Text("Cancel")
                        .font(.system(size: 15, weight: .medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("permissionCard.denyButton")
            }

            if armed {
                Text("Tap once more to confirm.")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(Color.danger)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.top, 2)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: ThemeConstants.cornerRadiusMedium, style: .continuous)
                .fill(Color.danger.opacity(0.12))
        )
        .overlay(
            RoundedRectangle(cornerRadius: ThemeConstants.cornerRadiusMedium, style: .continuous)
                .stroke(Color.danger, lineWidth: 1.5)
        )
    }

    @ViewBuilder
    private var affectedPathsSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Affected")
                .font(.system(size: 11, weight: .bold))
                .foregroundColor(.textSecondary)
                .textCase(.uppercase)
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(affectedPaths.prefix(10).enumerated()), id: \.offset) { _, path in
                    HStack(alignment: .top, spacing: 6) {
                        Text("•")
                            .font(.system(size: 12))
                            .foregroundColor(.textSecondary)
                        Text(path)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundColor(.textPrimary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                if affectedPaths.count > 10 {
                    Text("+ \(affectedPaths.count - 10) more")
                        .font(.system(size: 11))
                        .foregroundColor(.textSecondary)
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: ThemeConstants.cornerRadiusSmall, style: .continuous)
                    .fill(Color.glassShadow.opacity(0.12))
            )
        }
    }

    private var headline: String {
        let base = "\(reason.action)"
        if let count = itemCount, count > 1 {
            return "\(base) — \(count) items"
        }
        let resourceText = resourceLabel(for: resource, tool: reason.tool)
        return "\(base) — \(resourceText)"
    }

    private var actionButtonLabel: String {
        let label = IntentCopy.actionButton(
            tool: reason.tool,
            action: reason.action,
            tier: reason.tier.rawValue,
            itemCount: itemCount
        )
        return label.isEmpty ? (reason.action.isEmpty ? "Confirm" : reason.action) : label
    }

    private var confirmLabel: String {
        if armed { return "Tap again to confirm" }
        let verb = reason.action.isEmpty ? "Confirm" : reason.action
        return "Yes, \(verb)"
    }

    private func handleConfirmTap() {
        let now = Date()
        if armed,
           let expiry = armedExpiry,
           now <= expiry {
            // Second tap within window — commit.
            withAnimation(reduceMotion ? nil : AnimationConstants.snappy) {
                armed = false
            }
            armedExpiry = nil
            onConfirm()
            return
        }

        // Arm (or re-arm after expiry).
        withAnimation(reduceMotion ? nil : AnimationConstants.snappy) {
            armed = true
        }
        armedExpiry = now.addingTimeInterval(armingWindow)

        // Auto-disarm after the window elapses.
        let deadline = armedExpiry
        Task {
            try? await Task.sleep(nanoseconds: UInt64(armingWindow * 1_000_000_000))
            await MainActor.run {
                // Only disarm if we're still on the same arming cycle.
                if armedExpiry == deadline {
                    withAnimation(reduceMotion ? nil : AnimationConstants.snappy) {
                        armed = false
                    }
                    armedExpiry = nil
                }
            }
        }
    }
}

// MARK: - Shared helpers

/// Small eyebrow + body row used by T2/T3/T4.  Keeps the "Why" / "If
/// denied" rendering identical and token-driven across every tier.
@available(iOS 17.0, *)
@ViewBuilder
fileprivate func reasonRow(eyebrow: String, body: String) -> some View {
    VStack(alignment: .leading, spacing: 3) {
        Text(eyebrow)
            .font(.system(size: 11, weight: .bold))
            .foregroundColor(.textSecondary)
            .textCase(.uppercase)
        Text(body)
            .font(.system(size: 13))
            .foregroundColor(.textPrimary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Map a tool name to a best-effort SF Symbol.
@available(iOS 17.0, *)
fileprivate func toolIcon(for tool: String) -> String {
    switch tool {
    case "search_files":       return "magnifyingglass"
    case "read_document":      return "doc.text"
    case "browse_web":         return "globe"
    case "manage_notes":       return "note.text"
    case "apply_ops":          return "wand.and.stars"
    case "gen_image":          return "photo"
    case "create_dir":         return "folder.badge.plus"
    case "open_item":          return "arrow.up.forward.app"
    case "read_screen":        return "rectangle.on.rectangle"
    case "metadata":           return "info.circle"
    case "plan_ops", "planner": return "list.bullet.rectangle"
    default:                   return "hand.raised"
    }
}

#endif
