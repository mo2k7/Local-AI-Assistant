// SecurityTierTests.swift
// Tests for AIAgentCore/Security/SecurityTier.swift and GrantScope.enforcedScope.

import XCTest
@testable import AIAgentCore

final class SecurityTierTests: XCTestCase {

    func test_t0_lessThan_t4() {
        XCTAssertLessThan(SecurityTier.t0, SecurityTier.t4)
    }

    func test_orderingSatisfiesComparable() {
        let ordered: [SecurityTier] = [.t0, .t1, .t2, .t3, .t4]
        // Pair-wise strictly increasing.
        for i in 0..<(ordered.count - 1) {
            XCTAssertLessThan(ordered[i], ordered[i + 1])
        }
        // Sorting a shuffled list yields the canonical order.
        let shuffled: [SecurityTier] = [.t3, .t0, .t4, .t2, .t1]
        XCTAssertEqual(shuffled.sorted(), ordered)
    }

    func test_selfComparisonIsNotLess() {
        for t in SecurityTier.allCases {
            XCTAssertFalse(t < t)
        }
    }

    func test_codableRoundTrip() throws {
        for t in SecurityTier.allCases {
            let data = try JSONEncoder().encode(t)
            let decoded = try JSONDecoder().decode(SecurityTier.self, from: data)
            XCTAssertEqual(decoded, t)
        }
    }

    // MARK: - GrantScope.enforcedScope

    func test_enforcedScope_t3_downgradesToSingle() {
        XCTAssertEqual(
            GrantScope.enforcedScope(requested: .remember, tier: .t3),
            .single
        )
        XCTAssertEqual(
            GrantScope.enforcedScope(requested: .resource, tier: .t3),
            .single
        )
        XCTAssertEqual(
            GrantScope.enforcedScope(requested: .session, tier: .t3),
            .single
        )
    }

    func test_enforcedScope_t4_downgradesToSingle() {
        for requested in GrantScope.allCases {
            XCTAssertEqual(
                GrantScope.enforcedScope(requested: requested, tier: .t4),
                .single,
                "T4 must force .single regardless of requested scope (\(requested))"
            )
        }
    }

    func test_enforcedScope_t2_preservesRequested() {
        for requested in GrantScope.allCases {
            XCTAssertEqual(
                GrantScope.enforcedScope(requested: requested, tier: .t2),
                requested,
                "T2 must preserve requested scope (\(requested))"
            )
        }
    }

    func test_enforcedScope_t1_preservesRequested() {
        for requested in GrantScope.allCases {
            XCTAssertEqual(
                GrantScope.enforcedScope(requested: requested, tier: .t1),
                requested
            )
        }
    }

    func test_enforcedScope_t0_preservesRequested() {
        for requested in GrantScope.allCases {
            XCTAssertEqual(
                GrantScope.enforcedScope(requested: requested, tier: .t0),
                requested
            )
        }
    }

    // MARK: - displayName

    func test_displayNamesAreDistinct() {
        let names = SecurityTier.allCases.map { $0.displayName }
        XCTAssertEqual(Set(names).count, names.count)
        for n in names {
            XCTAssertFalse(n.isEmpty)
        }
    }

    func test_grantScopeDisplayNamesAreDistinctAndNonEmpty() {
        let names = GrantScope.allCases.map { $0.displayName }
        XCTAssertEqual(Set(names).count, names.count)
        for n in names { XCTAssertFalse(n.isEmpty) }
    }

    // MARK: - AuthorizationToken

    func test_authorizationToken_defaultsAuthorizedAtToNow() {
        let before = Date().addingTimeInterval(-1)
        let tok = AuthorizationToken(sessionID: UUID(), grantID: nil, tool: "read_document")
        let after = Date().addingTimeInterval(1)
        XCTAssertGreaterThanOrEqual(tok.authorizedAt, before)
        XCTAssertLessThanOrEqual(tok.authorizedAt, after)
    }

    func test_authorizationToken_equatable() {
        let session = UUID()
        let grantID = UUID()
        let at = Date(timeIntervalSince1970: 1_700_000_000)
        let a = AuthorizationToken(sessionID: session, grantID: grantID, tool: "x", authorizedAt: at)
        let b = AuthorizationToken(sessionID: session, grantID: grantID, tool: "x", authorizedAt: at)
        XCTAssertEqual(a, b)
    }
}
