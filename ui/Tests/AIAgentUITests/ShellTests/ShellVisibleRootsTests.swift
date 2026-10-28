#if os(macOS)
import Foundation
import Testing
@testable import AIAgentApp

/// Workspaces with several folders, slice C (docs/shell-protocol.md §2.1 `visible_roots`): a
/// project's VM run sees only its own folders. agentd's half is
/// `tests/unit/test_agentd_server.py` and the VM selftest's visibility checks.
@Suite("Slice C: visible_roots keep a project's VM run in its own folders")
struct ShellVisibleRootsTests {
    private let site = "/Users/o/site", ref = "/Users/o/ref", other = "/Users/o/other"
    private var roots: [String] { [other, ref, site] }

    @Test func withoutAListARunSeesEverySharedFolder() {
        #expect(AgentVMRunner.visibility(roots: roots, wanted: nil, cwd: site, skills: nil) == .all)
    }

    @Test func aProjectsRunSeesOnlyItsFoldersAmongTheShared() {
        #expect(AgentVMRunner.visibility(roots: roots, wanted: [site, ref], cwd: "\(site)/src", skills: nil)
                == .only([ref, site]))
        // A folder that isn't shared is never added; nothing outside the list is shown.
        #expect(AgentVMRunner.visibility(roots: roots, wanted: [site, "/Users/o/elsewhere"], cwd: site, skills: nil)
                == .only([site]))
    }

    @Test func aCwdOutsideTheProjectsFoldersLeavesTheRunToTheHost() {
        #expect(AgentVMRunner.visibility(roots: roots, wanted: [site], cwd: other, skills: nil) == .outside)
        #expect(AgentVMRunner.visibility(roots: roots, wanted: [], cwd: site, skills: nil) == .outside)
        // A prefix that isn't a path boundary doesn't count.
        #expect(AgentVMRunner.visibility(roots: roots, wanted: [site], cwd: "\(site)-old", skills: nil) == .outside)
    }

    @Test func theSkillsFolderStaysReadableWhenItIsSharedOnItsOwn() {
        let skills = "/Users/o/.aiagent/skills"
        #expect(AgentVMRunner.visibility(roots: roots, wanted: [site], cwd: site, skills: skills)
                == .only([site, skills]))
        // Inside a shared folder it is that folder's to show or hide.
        #expect(AgentVMRunner.visibility(roots: roots, wanted: [site], cwd: site, skills: "\(other)/skills")
                == .only([site]))
    }

    // MARK: The payload

    private func parsed(_ value: Any?) -> [String]?? {
        var payload: [String: Any] = [
            "run_id": "r1", "session_id": "chat-1", "command": "true", "timeout_s": 5, "background": false,
            "base_path": ShellFixture.path, "allowed_roots": [site, ref], "home": "/Users/o",
            "hard_denied_writes": ["/Users/o/backend"],
        ]
        if let value { payload["visible_roots"] = value }
        guard case .success(let p) = ShellRunPayload.parse(payload) else { return .none }
        return .some(p.run.visibleRoots)
    }

    @Test func visibleRootsOnlyEverNarrowTheAllowedRoots() {
        #expect(parsed(nil) == .some(nil))
        #expect(parsed([String]()) == .some([]))
        #expect(parsed([site, ref]) == .some([site, ref]))
        #expect(parsed(["\(site)/src"]) == .some(["\(site)/src"]))
        #expect(parsed([other]) == .none)                       // not granted to this run
        #expect(parsed(["/Users/o"]) == .none)                  // holds the roots
        #expect(parsed(["\(site)/../other"]) == .none)
        #expect(parsed(["relative"]) == .none)
        #expect(parsed(site) == .none)
        #expect(parsed((0..<65).map { "\(site)/f\($0)" }) == .none)
    }
}
#endif
