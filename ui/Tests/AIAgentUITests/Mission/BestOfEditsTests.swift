#if os(macOS)
import Foundation
import SwiftUI
import Testing
@testable import AIAgentApp

// Session 3, landing 2: best-of-N versions that make real changes, each in its own copy. The
// owner reviews the chosen version's exact changes, then lands them with Touch ID.

@MainActor
private final class EditsTransport: MissionTransport {
    var calls: [(method: String, params: [String: Any])] = []
    var replies: [String: String] = [:]
    var log: [String] = []

    func sendMissionRPC(method: String, params: [String: AnyCodable]) async throws -> String {
        log.append("rpc:\(method)")
        calls.append((method, params.mapValues(\.value)))
        return replies[method] ?? "{}"
    }
}

private struct Cancelled: Error {}

@MainActor
private final class AllowAuth: OwnerAuthorizing {
    func authorize(reason: String) async -> Bool { true }
}

private let group = "bestof-00112233445566778899aabbccddeeff"
private let runA = "run-0123456789abcdef0123456789abcdef"

private func groupJSON(edits: Bool, landing: String = "null") -> String {
    #"{"group_id":"\#(group)","task":"Fix the flaky test","workspace_id":"general","mode":"direct","state":"comparing","variants":[{"run_id":"\#(runA)","letter":"A","approach":"direct","model":null,"label":"A · Direct"}],"chosen_run_id":null,"follow_up_run_id":null,"created_ms":1,"edits":\#(edits),"landing":\#(landing),"clones_left":0}"#
}

private let diffJSON = #"{"changes":[{"root":"/Users/me/p","relative":"src/api.ts","kind":"changed","diff":"--- a/src/api.ts\n+++ b/src/api.ts\n@@ -1 +1 @@\n-old\n+new\n","note":null},{"root":"/Users/me/p","relative":"logo.png","kind":"added","diff":null,"note":"binary or larger than 256 KB"}],"digest":"sha256:abc","truncated":false}"#

private let landedJSON = groupJSON(edits: true, landing: #"{"landed":2,"refused":0,"conflicts":0,"undo_tokens":["land-1"],"summary":"Changes to your folders: 2 landed, 0 not landed, 0 conflicts."}"#)

@MainActor
private func environment(_ transport: EditsTransport, auth: @escaping @MainActor () async throws -> Void = {}) -> WorkspaceEnvironment {
    WorkspaceEnvironment(store: RunStore(), client: PreviewRunsClient(),
                         workspaces: WorkspaceStore(persistence: InMemoryWorkspacePersistence(), auth: AllowAuth()),
                         grantFolder: { _ in }, mission: MissionClient(transport: transport, ownerAuth: auth))
}

@Suite("Best-of-N with real edits")
@MainActor
struct BestOfEditsTests {
    @Test func theEditGroupFixtureAndALandedGroupDecode() throws {
        let fixture = try JSONDecoder().decode(BestOfGroup.self, from: missionFixture("best_of_group"))
        #expect(fixture.edits && fixture.landing == nil && fixture.clonesLeft == 0)
        let landed = try JSONDecoder().decode(BestOfGroup.self, from: Data(landedJSON.utf8))
        #expect(landed.landing?.landed == 2 && landed.landing?.undoTokens == ["land-1"])
        // A backend from before landing 2 sends none of the new fields.
        let old = #"{"group_id":"g","task":"t","workspace_id":"general","mode":"direct","state":"running","variants":[],"chosen_run_id":null,"follow_up_run_id":null,"created_ms":1}"#
        let plain = try JSONDecoder().decode(BestOfGroup.self, from: Data(old.utf8))
        #expect(!plain.edits && plain.landing == nil && plain.clonesLeft == 0)
    }

    @Test func theClientAsksForTheDiffAndTheEstimate() async throws {
        let transport = EditsTransport()
        transport.replies["bestof.diff"] = diffJSON
        transport.replies["bestof.estimate"] = #"{"low_usd":0.06,"typical_usd":0.09,"high_usd":0.3,"basis":"recent"}"#
        let client = MissionClient(transport: transport, ownerAuth: {})
        let diff = try await client.bestOfDiff(group, run: runA)
        #expect(diff.digest == "sha256:abc" && diff.changes.count == 2 && diff.changes[1].note != nil)
        #expect(transport.calls[0].params["group_id"] as? String == group)
        #expect(transport.calls[0].params["run_id"] as? String == runA)
        let estimate = try await client.bestOfEstimate(n: 3, model: "gemini-3-flash")
        #expect(estimate.typicalUSD == 0.09 && estimate.basis == "recent")
        #expect(transport.calls[1].params["n"] as? Int == 3)
    }

    @Test func landingAsksForTouchIDFirstAndSendsTheReviewedDigest() async throws {
        let transport = EditsTransport()
        transport.replies["bestof.choose"] = landedJSON
        let client = MissionClient(transport: transport, ownerAuth: { transport.log.append("auth") })
        let landed = try await client.bestOfLand(group, run: runA, digest: "sha256:abc")
        #expect(transport.log == ["auth", "rpc:bestof.choose"])
        #expect(transport.calls[0].params["digest"] as? String == "sha256:abc")
        #expect(transport.calls[0].params["owner_authenticated"] as? Bool == true)
        #expect(landed.landing?.landed == 2)
        let refusing = MissionClient(transport: transport, ownerAuth: { throw Cancelled() })
        await #expect(throws: Cancelled.self) {
            _ = try await refusing.bestOfLand(group, run: runA, digest: "sha256:abc")
        }
        #expect(transport.calls.count == 1)                   // nothing sent without Touch ID
    }

    @Test func startingWithEditsSendsTheFlag() async throws {
        let transport = EditsTransport()
        transport.replies["bestof.start"] = groupJSON(edits: true)
        let client = MissionClient(transport: transport, ownerAuth: {})
        _ = try await client.bestOfStart(task: "Fix it", n: 2, edits: true)
        _ = try await client.bestOfStart(task: "Fix it", n: 2)
        #expect(transport.calls[0].params["edits"] as? Bool == true)
        #expect(transport.calls[1].params["edits"] == nil)    // older backends never see it
    }

    @Test func choosingAnEditVersionOpensItsReviewAndLandingLandsIt() async {
        let transport = EditsTransport()
        transport.replies["bestof.list"] = #"{"groups":[\#(groupJSON(edits: true))]}"#
        transport.replies["bestof.diff"] = diffJSON
        transport.replies["bestof.choose"] = landedJSON
        let env = environment(transport)
        await env.refreshBestOf()
        await env.chooseVariant(group: group, run: runA)
        #expect(!transport.log.contains("rpc:bestof.choose"))  // nothing lands before review
        let review = env.landReview
        #expect(review?.diff.digest == "sha256:abc" && review?.runID == runA)
        guard let review else { return }
        await env.landVariant(review)
        let choose = transport.calls.first { $0.method == "bestof.choose" }
        #expect(choose?.params["digest"] as? String == "sha256:abc")
        #expect(transport.calls.last?.method == "bestof.list")      // the group list refreshes
        #expect(env.landReview == nil)
        #expect(env.toast == "Landed this version: 2 changes. The other versions' copies were removed.")
    }

    @Test func aNewRunWithRealChangesStartsAnEditGroup() async {
        let transport = EditsTransport()
        transport.replies["bestof.start"] = groupJSON(edits: true)
        transport.replies["bestof.list"] = #"{"groups":[]}"#
        let env = environment(transport)
        var draft = NewRunDraft(task: "Fix the flaky test")
        draft.bestOf = 2
        draft.bestOfEdits = true
        await env.startNewRun(draft)
        let start = transport.calls.first { $0.method == "bestof.start" }
        #expect(start?.params["edits"] as? Bool == true)
    }

    @Test func theNewRunSheetOffersRealChangesAndSaysWhatItMayCost() throws {
        let recent = BestOfEstimate(lowUSD: 0.06, typicalUSD: 0.09, highUSD: 0.3, basis: "recent")
        #expect(NewRunSheet.estimateLine(recent) == "About $0.09 (from $0.06 to $0.30), from your recent runs")
        let typical = BestOfEstimate(lowUSD: 0.115, typicalUSD: 0.23, highUSD: 0.69, basis: "typical")
        #expect(NewRunSheet.estimateLine(typical) == "About $0.23 (from $0.12 to $0.69), for a typical run")
        var draft = NewRunDraft(task: "Fix the flaky test")
        draft.bestOf = 3
        draft.bestOfEdits = true
        let sheet = NewRunSheet(draft: .constant(draft), workspaceName: "Ledger App", availableSkills: [],
                                bestOfAvailable: true, onCancel: {}, onStart: { _ in },
                                estimate: { _ in recent })
        for scheme in [ColorScheme.light, .dark] {
            let renderer = ImageRenderer(content: sheet.environment(\.colorScheme, scheme))
            renderer.scale = 1
            #expect(renderer.nsImage != nil)
        }
    }

    @Test func theSamePathInTwoFoldersIsTwoRowsWithTheirFolders() {
        let a = HeldChange(root: "/Users/me/app", relative: "README.md", kind: "changed", diff: "-a\n+b\n", note: nil)
        let b = HeldChange(root: "/Users/me/docs", relative: "README.md", kind: "changed", diff: "-c\n+d\n", note: nil)
        #expect(a.key != b.key)                                   // never one row for both
        let diff = HeldDiff(changes: [a, b], digest: "sha256:x", truncated: false)
        #expect(BestOfLandSheet.displayPath(a, in: diff) == "app/README.md")
        #expect(BestOfLandSheet.displayPath(b, in: diff) == "docs/README.md")
        let other = HeldChange(root: "/Volumes/backup/app", relative: "README.md", kind: "changed", diff: nil, note: nil)
        let duplicate = HeldDiff(changes: [a, other], digest: "sha256:z", truncated: false)
        #expect(BestOfLandSheet.displayPath(a, in: duplicate) == "/Users/me/app/README.md")
        #expect(BestOfLandSheet.displayPath(other, in: duplicate) == "/Volumes/backup/app/README.md")
        let single = HeldDiff(changes: [a], digest: "sha256:y", truncated: false)
        #expect(BestOfLandSheet.displayPath(a, in: single) == "README.md")
        #expect(BestOfLandSheet.countLine(diff) == "2 files: 2 changed")
    }

    @Test func theReviewSheetRenders() throws {
        let diff = try JSONDecoder().decode(HeldDiff.self, from: Data(diffJSON.utf8))
        let review = LandReview(groupID: group, runID: runA, label: "A · Direct", task: "Fix the flaky test", diff: diff)
        let view = BestOfLandSheet(review: review, onLand: {}, onCancel: {}).frame(width: 640, height: 520)
        for scheme in [ColorScheme.light, .dark] {
            let renderer = ImageRenderer(content: view.environment(\.colorScheme, scheme))
            renderer.scale = 1
            #expect(renderer.nsImage != nil)
        }
        #expect(BestOfLandSheet.title(review) == "Land A · Direct's changes?")
        #expect(BestOfLandSheet.countLine(diff) == "2 files: 1 changed, 1 added")
    }
}
#endif
