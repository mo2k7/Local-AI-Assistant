//
//  PermissionCard.swift
//  AIAgentUI
//
//  Tier-aware permission attestation card.  Wave 3b Agent K, design-
//  system pass Agent Y (2026-04-17).
//
//  Per spec §5.9 (`docs/superpowers/specs/2026-04-16-siri-intents-design.md`)
//  the card renders one of five variants driven by `reason.tier`:
//
//  - T0 — silent; never shown.
//  - T1 — subtle single-line banner; auto-approves after 3 s.
//  - T2 — confirm card with Allow/Deny + scope picker.
//  - T3 — danger-accented warning card with an action-verb button.
//  - T4 — full-overlay critical card requiring a two-tap confirmation
//         with an animated armed-state background.
//
//  This file is the tier dispatcher — the visual tokens live in
//  `PermissionCardVariants.swift` alongside the T1/T2/T3/T4 sub-views.
//  See the header of that file for the design-system notes.
//
//  Response wiring (Wave 3b integration seam):
//  -----------------------------------------------
//  The card posts a `Notification.Name.permissionResponseReceived`
//  with the reason ID + response string when the user taps Allow /
//  Deny / confirms T4.  A future Wave 5 agent wires this notification
//  to a real `PermissionUserResponseProvider` main-app impl so the
//  `PermissionBroker` can complete its suspended `authorize` call.
//

#if os(iOS)

import SwiftUI
import AIAgentCore

// MARK: - Notifications

extension Notification.Name {
    /// Emitted when the user taps Allow / Deny / confirms on a
    /// `PermissionCard`.  `userInfo`:
    /// - `"reasonID"`: `String` (UUID)
    /// - `"response"`: `"allowed"` | `"denied"`
    /// - `"scope"`: `String` (`GrantScope.rawValue`) — only for `"allowed"`.
    static let permissionResponseReceived = Notification.Name(
        "aiagent.permissionResponseReceived"
    )
}

// MARK: - Response model

/// Shape of a user response posted through ``Notification.Name.permissionResponseReceived``.
enum PermissionUserResponse: Equatable {
    case allowed(scope: GrantScope)
    case denied
}

// MARK: - Tier-agnostic entry point

/// Tier-dispatching permission card.  Clients render `PermissionCard`
/// directly and it selects the right variant based on `reason.tier`.
///
/// The card accepts the protocol existential (so it works with both
/// the concrete `PermissionReason` value type and the Progress-side
/// `PermissionReasonBridge`) plus an optional `ResourceIdentifier`.
/// When the resource is absent — because the card is being rendered
/// from a `SessionSnapshot` whose `permissionPrompt` is a bridge
/// without resource info — the resource row degrades gracefully.
@available(iOS 17.0, *)
struct PermissionCard: View {

    /// Any conformer — concrete `PermissionReason` or the
    /// `PermissionReasonBridge`.  Existential so this view has a single
    /// entry point across both producers.
    let reason: any PermissionReasonProtocol

    /// Optional resource identifier.  Only the concrete
    /// `PermissionReason` carries this; the bridge does not.
    let resource: ResourceIdentifier?

    /// Owning session — used to bind the response notification.
    let sessionID: UUID

    /// Optional item count for bulk destructive ops (applied only when
    /// tier == .t3 / .t4 and the tool supports bulk — see `files` apply).
    let itemCount: Int?

    /// Optional affected-paths list shown on T4 cards.
    let affectedPaths: [String]

    init(
        reason: any PermissionReasonProtocol,
        sessionID: UUID,
        resource: ResourceIdentifier? = nil,
        itemCount: Int? = nil,
        affectedPaths: [String] = []
    ) {
        self.reason = reason
        self.sessionID = sessionID
        self.resource = resource
        self.itemCount = itemCount
        self.affectedPaths = affectedPaths
    }

    /// Convenience init for the concrete `PermissionReason` — forwards
    /// its `resource` automatically.
    init(
        reason: PermissionReason,
        sessionID: UUID,
        itemCount: Int? = nil,
        affectedPaths: [String] = []
    ) {
        self.reason = reason
        self.sessionID = sessionID
        self.resource = reason.resource
        self.itemCount = itemCount
        self.affectedPaths = affectedPaths
    }

    // MARK: - Response-routing state

    /// Guards against double-posting when the user taps twice in rapid
    /// succession (SwiftUI may fire the tap handler twice on some paths).
    @State private var respondedTo: Bool = false

    // MARK: - M-10: response channel is unwired
    //
    // The Allow/Deny/Confirm buttons post `.permissionResponseReceived`,
    // but a repo-wide search finds NO observer for it — the Wave-5
    // `PermissionUserResponseProvider` main-app bridge was never built,
    // so taps go nowhere and the `PermissionBroker`'s suspended
    // `authorize` call can never be completed from here. Rather than let
    // the buttons LOOK functional, we render the card disabled + dimmed
    // with an "unavailable" footnote until the response channel lands.
    //
    // TODO(Wave 5): wire `.permissionResponseReceived` to a real
    // `PermissionUserResponseProvider` impl, then set
    // `responseChannelWired = true` to re-enable interaction.
    private let responseChannelWired = false

    @ViewBuilder
    var body: some View {
        if reason.tier == .t0 {
            // T0 never renders — the broker auto-approves silently.
            EmptyView()
        } else if responseChannelWired {
            tierCard
        } else {
            // No observer consumes the response — present the card but
            // make it visibly non-interactive so it doesn't masquerade
            // as a working control (M-10).
            VStack(alignment: .leading, spacing: 6) {
                tierCard
                    .disabled(true)
                    .allowsHitTesting(false)
                    .opacity(0.55)
                Label(
                    "Respond in the AI Agent app — in-snippet approval isn't available yet.",
                    systemImage: "exclamationmark.circle"
                )
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(.textSecondary)
                .accessibilityIdentifier("permissionCard.unavailableNotice")
            }
        }
    }

    @ViewBuilder
    private var tierCard: some View {
        switch reason.tier {
        case .t0:
            // T0 never renders — the broker auto-approves silently.
            EmptyView()
        case .t1:
            T1Banner(
                reason: reason,
                resource: resource,
                onAutoApprove: { post(.allowed(scope: .single)) }
            )
            .accessibilityIdentifier("permissionCard.t1")
        case .t2:
            T2Card(
                reason: reason,
                resource: resource,
                itemCount: itemCount,
                onAllow: { scope in post(.allowed(scope: scope)) },
                onDeny: { post(.denied) }
            )
            .accessibilityIdentifier("permissionCard.t2")
        case .t3:
            T3WarningCard(
                reason: reason,
                resource: resource,
                itemCount: itemCount,
                onAllow: { post(.allowed(scope: .single)) },
                onDeny: { post(.denied) }
            )
            .accessibilityIdentifier("permissionCard.t3")
        case .t4:
            T4CriticalOverlay(
                reason: reason,
                resource: resource,
                itemCount: itemCount,
                affectedPaths: affectedPaths,
                onConfirm: { post(.allowed(scope: .single)) },
                onDeny: { post(.denied) }
            )
            .accessibilityIdentifier("permissionCard.t4")
        }
    }

    // MARK: - Response posting

    private func post(_ response: PermissionUserResponse) {
        guard !respondedTo else { return }
        respondedTo = true

        var userInfo: [String: Any] = [
            "reasonID": reason.id.uuidString,
            "sessionID": sessionID.uuidString,
        ]
        switch response {
        case .allowed(let scope):
            userInfo["response"] = "allowed"
            userInfo["scope"] = scope.rawValue
        case .denied:
            userInfo["response"] = "denied"
        }

        NotificationCenter.default.post(
            name: .permissionResponseReceived,
            object: nil,
            userInfo: userInfo
        )
    }
}

#endif
