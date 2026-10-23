// PlanModeBridge.swift
// Part of AIAgentCore — Phase 1 of the Siri App Intents redesign.
// See docs/superpowers/specs/2026-04-16-siri-intents-design.md §7.5.
//
// Converts a Plan Mode approval into a `PermissionReason` + `Grant` tagged
// with the plan's UUID. When `files` action=apply subsequently executes with a
// matching `planID`, `PermissionBroker` finds the grant via `GrantStore` and
// auto-approves. Sub-operations bound by the plan's affected resources also
// proceed silently; sub-ops that stray outside the plan are rejected with a
// `policy_violation_plan_drift` event.

import Foundation

/// Namespace for the Plan Mode × attestation bridge (§7.5).
public enum PlanModeBridge {

    // MARK: - Consequence copy

    /// Standard consequence text for "plan won't run". Kept here so the
    /// wording stays consistent across the main app's Plan Mode UI and any
    /// other surface that creates plan grants.
    public static let defaultConsequenceText = "The plan won't run."

    /// Standard action verb for plan execution attestations.
    public static let defaultActionText = "Execute plan"

    // MARK: - Public API

    /// Constructs the `PermissionReason` that Plan Mode emits on user
    /// approval.
    ///
    /// The resource is a `.composite(...)` of every resource the plan
    /// touches, so a single grant covers the whole plan and the broker can
    /// look it up verbatim when `files` action=apply runs.
    ///
    /// - Parameters:
    ///   - planID: The plan UUID — used by the broker to bind the resulting
    ///     `Grant` to a specific plan execution.
    ///   - planRationale: "Why this plan" prose from the Plan Mode approval
    ///     UI. Lands verbatim in the permission card's `purpose` field.
    ///     Must meet the 20-500 char constraint; callers should ensure that
    ///     before passing. See `PermissionReason.init` for validation.
    ///   - affectedResources: Every resource the plan's sub-operations will
    ///     touch. The broker uses this set to bound sub-op authorization
    ///     (see `isBoundedBy(...)`).
    ///   - sessionID: Session in which the plan was approved.
    ///   - action: Override for the action verb (defaults to "Execute plan").
    ///   - consequence: Override for the consequence text.
    ///   - tier: Target tier for the attestation — defaults to `.t3`
    ///     because plan execution is always destructive.
    /// - Throws: `PermissionReasonError` if the supplied prose violates the
    ///   schema validation rules in `PermissionReason.init`.
    public static func createPermissionFromPlanApproval(
        planID: UUID,
        planRationale: String,
        affectedResources: [ResourceIdentifier],
        sessionID: UUID,
        action: String = defaultActionText,
        consequence: String = defaultConsequenceText,
        tier: SecurityTier = .t3
    ) throws -> PermissionReason {
        let resource: ResourceIdentifier
        switch affectedResources.count {
        case 0:
            // No sub-ops touch discrete resources — bind to the plan itself.
            resource = .planID(planID)
        case 1:
            resource = affectedResources[0]
        default:
            resource = .composite(affectedResources)
        }

        return try PermissionReason(
            tool: "files",
            action: action,
            resource: resource,
            purpose: planRationale,
            consequence: consequence,
            scope: .single,    // §5.6 — T3 forces `.single` regardless, but be explicit.
            tier: tier,
            sessionID: sessionID
        )
    }

    /// Persist the plan-approval grant into a `GrantStore` so the broker can
    /// find it on the subsequent `files` action=apply call. Convenience wrapper over
    /// `createPermissionFromPlanApproval` + `GrantStore.createGrant`.
    ///
    /// - Returns: The created `Grant`.
    @discardableResult
    public static func persistGrant(
        planID: UUID,
        planRationale: String,
        affectedResources: [ResourceIdentifier],
        sessionID: UUID,
        grantStore: GrantStore,
        policyVersion: String = "1.0"
    ) throws -> Grant {
        let reason = try createPermissionFromPlanApproval(
            planID: planID,
            planRationale: planRationale,
            affectedResources: affectedResources,
            sessionID: sessionID
        )
        return grantStore.createGrant(
            reason: reason,
            scope: .single,
            source: .planModeApproval,
            planID: planID,
            policyVersion: policyVersion
        )
    }

    /// Whether `subOpResource` is covered by the plan's approved set.
    ///
    /// Used by the broker when executing a sub-operation inside `files` apply:
    /// if the sub-op's target isn't in `approvedResources`, the broker emits
    /// a `policy_violation_plan_drift` audit event and rejects the call.
    ///
    /// Composite resources are recursively unwrapped — a plan that approves
    /// `.composite([folderA, folderB])` covers both `folderA` and `folderB`
    /// individually.
    public static func isBoundedBy(
        subOpResource: ResourceIdentifier,
        planID: UUID,
        approvedResources: [ResourceIdentifier]
    ) -> Bool {
        // The plan's own ID is always "self-bounded" — useful when callers
        // want to short-circuit the check for whole-plan operations.
        if case .planID(let id) = subOpResource, id == planID {
            return true
        }
        let targetKey = subOpResource.lookupKey
        for resource in approvedResources {
            if resource.lookupKey == targetKey { return true }
            // Unwrap composites recursively.
            if case .composite(let children) = resource {
                if isBoundedBy(
                    subOpResource: subOpResource,
                    planID: planID,
                    approvedResources: children
                ) {
                    return true
                }
            }
        }
        return false
    }
}
