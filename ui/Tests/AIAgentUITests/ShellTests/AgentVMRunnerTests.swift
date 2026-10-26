import Foundation
import Testing
@testable import AIAgentApp

@Test
func vmRunsOnlyInsideAGrantedFolder() {
    let roots = [URL(fileURLWithPath: "/Users/me/Projects/site"), URL(fileURLWithPath: "/Users/me/Docs")]
    #expect(AgentVMRunner.eligibleRoots(cwd: "/Users/me/Projects/site/src", allowedRoots: roots)
        == ["/Users/me/Docs", "/Users/me/Projects/site"])
    #expect(AgentVMRunner.eligibleRoots(cwd: "/Users/me/Projects/site", allowedRoots: roots) != nil)
    #expect(AgentVMRunner.eligibleRoots(cwd: "/Users/me/Projects/sitemap", allowedRoots: roots) == nil)
    #expect(AgentVMRunner.eligibleRoots(cwd: "/Users/me", allowedRoots: roots) == nil)
}

@Test
func guestSystemFoldersAreNeverMountPoints() {
    let roots = [URL(fileURLWithPath: "/etc"), URL(fileURLWithPath: "/tmp/x")]
    #expect(AgentVMRunner.eligibleRoots(cwd: "/etc/ssh", allowedRoots: roots) == nil)
}

@Test
func laneCommandStartsInTheSessionCwd() {
    #expect(AgentVMRunner.framed(command: "rg -n todo", cwd: "/Users/me/it's here")
        == "cd '/Users/me/it'\\''s here' && rg -n todo")
}
