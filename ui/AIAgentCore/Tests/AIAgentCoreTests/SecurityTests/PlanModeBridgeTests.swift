// PlanModeBridgeTests.swift
// Tests for AIAgentCore/Security/PlanModeBridge.swift

import XCTest
@testable import AIAgentCore

final class PlanModeBridgeTests: XCTestCase {

    // MARK: - createPermissionFromPlanApproval

    func test_createPermissionFromPlanApproval_returnsValidReason() throws {
        let planID = UUID()
        let sessionID = UUID()
        let rationale = "This plan moves 3 screenshots off the desktop."
        let resources: [ResourceIdentifier] = [
            .filePath("/Users/me/Desktop/a.png"),
            .filePath("/Users/me/Desktop/b.png"),
            .filePath("/Users/me/Desktop/c.png"),
        ]

        let reason = try PlanModeBridge.createPermissionFromPlanApproval(
            planID: planID,
            planRationale: rationale,
            affectedResources: resources,
            sessionID: sessionID
        )

        XCTAssertEqual(reason.tool, "apply_ops")
        XCTAssertEqual(reason.action, PlanModeBridge.defaultActionText)
        XCTAssertEqual(reason.consequence, PlanModeBridge.defaultConsequenceText)
        XCTAssertEqual(reason.tier, .t3)
        // T3 enforces `.single` regardless.
        XCTAssertEqual(reason.scope, .single)
        XCTAssertEqual(reason.sessionID, sessionID)

        // Resource should be a composite of all three paths.
        if case .composite(let children) = reason.resource {
            XCTAssertEqual(children.count, 3)
        } else {
            XCTFail("Expected .composite resource, got \(reason.resource)")
        }
    }

    func test_createPermissionFromPlanApproval_purposeIsRationale() throws {
        let planID = UUID()
        let rationale = String(repeating: "Because the user asked. ", count: 3)

        let reason = try PlanModeBridge.createPermissionFromPlanApproval(
            planID: planID,
            planRationale: rationale,
            affectedResources: [.folder("/tmp/x")],
            sessionID: UUID()
        )
        XCTAssertEqual(reason.purpose, rationale)
    }

    func test_createPermissionFromPlanApproval_singleResource_unwrappedFromComposite() throws {
        let planID = UUID()
        let reason = try PlanModeBridge.createPermissionFromPlanApproval(
            planID: planID,
            planRationale: "Move the one file the user requested explicitly.",
            affectedResources: [.filePath("/tmp/solo.txt")],
            sessionID: UUID()
        )
        // 1 resource → directly used, no .composite wrapping.
        XCTAssertEqual(reason.resource, .filePath("/tmp/solo.txt"))
    }

    func test_createPermissionFromPlanApproval_zeroResources_usesPlanID() throws {
        let planID = UUID()
        let reason = try PlanModeBridge.createPermissionFromPlanApproval(
            planID: planID,
            planRationale: "A plan with no discrete resource targets.",
            affectedResources: [],
            sessionID: UUID()
        )
        XCTAssertEqual(reason.resource, .planID(planID))
    }

    // MARK: - isBoundedBy

    func test_isBoundedBy_subOpInAffectedResources_returnsTrue() {
        let planID = UUID()
        let approved: [ResourceIdentifier] = [
            .filePath("/Users/me/Desktop/a.png"),
            .folder("/Users/me/Documents"),
        ]

        XCTAssertTrue(PlanModeBridge.isBoundedBy(
            subOpResource: .filePath("/Users/me/Desktop/a.png"),
            planID: planID,
            approvedResources: approved
        ))

        XCTAssertTrue(PlanModeBridge.isBoundedBy(
            subOpResource: .folder("/Users/me/Documents"),
            planID: planID,
            approvedResources: approved
        ))
    }

    func test_isBoundedBy_subOpOutsidePlan_returnsFalse() {
        let planID = UUID()
        let approved: [ResourceIdentifier] = [
            .filePath("/Users/me/Desktop/a.png"),
        ]
        XCTAssertFalse(PlanModeBridge.isBoundedBy(
            subOpResource: .filePath("/etc/passwd"),
            planID: planID,
            approvedResources: approved
        ))
    }

    func test_isBoundedBy_unwrapsCompositeChildren() {
        let planID = UUID()
        let approved: [ResourceIdentifier] = [
            .composite([
                .filePath("/Users/me/a.png"),
                .filePath("/Users/me/b.png"),
            ]),
        ]
        XCTAssertTrue(PlanModeBridge.isBoundedBy(
            subOpResource: .filePath("/Users/me/b.png"),
            planID: planID,
            approvedResources: approved
        ))
    }

    func test_isBoundedBy_planIDSelf_returnsTrue() {
        let planID = UUID()
        XCTAssertTrue(PlanModeBridge.isBoundedBy(
            subOpResource: .planID(planID),
            planID: planID,
            approvedResources: []
        ))
    }

    // MARK: - persistGrant

    func test_persistGrant_writesGrantToStore() throws {
        let userDefaults = UserDefaultsBackendMock()
        let keychain = KeychainBackendMock()
        let store = GrantStore(userDefaults: userDefaults, keychain: keychain)

        let planID = UUID()
        let sessionID = UUID()
        let resources: [ResourceIdentifier] = [.folder("/tmp/plan-target")]

        let grant = try PlanModeBridge.persistGrant(
            planID: planID,
            planRationale: "The user approved moving files out of /tmp/plan-target.",
            affectedResources: resources,
            sessionID: sessionID,
            grantStore: store
        )

        XCTAssertEqual(grant.source, .planModeApproval)
        XCTAssertEqual(grant.planID, planID)
        XCTAssertEqual(grant.scope, .single)
        XCTAssertEqual(grant.reason.tool, "apply_ops")
    }
}
