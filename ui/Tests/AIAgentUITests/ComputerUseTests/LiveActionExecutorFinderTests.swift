import Foundation
import Testing
@testable import AIAgentApp

/// open_app couldn't open Finder: it lives in /System/Library/CoreServices, outside every
/// app folder the executor searches, so a computer-use task that started with "In Finder…"
/// failed on its first step and fell back to keystrokes in whatever was in front. Finder is
/// now allowed by its exact path only; nothing else in CoreServices (System Events, Installer,
/// …) becomes reachable. Tests never launch anything.
@Suite("Computer use · open_app reaches Finder only")
struct LiveActionExecutorFinderTests {

    private func makeApp(_ dir: URL, file: String, name: String, id: String) throws -> URL {
        let app = dir.appendingPathComponent("\(file).app")
        try FileManager.default.createDirectory(at: app.appendingPathComponent("Contents"),
                                                withIntermediateDirectories: true)
        let info: [String: Any] = ["CFBundleName": name, "CFBundleIdentifier": id]
        try (info as NSDictionary).write(to: app.appendingPathComponent("Contents/Info.plist"))
        return app
    }

    @Test func anExplicitlyAllowedAppResolvesByNameAndBundleIDButItsNeighboursDont() throws {
        let fm = FileManager.default
        let core = fm.temporaryDirectory.appendingPathComponent("cu-core-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: core) }
        try fm.createDirectory(at: core, withIntermediateDirectories: true)
        let finder = try makeApp(core, file: "Finder", name: "Finder", id: "test.finder")
        let events = try makeApp(core, file: "System Events", name: "System Events", id: "test.events")

        func resolve(_ name: String, lookup: @escaping (String) -> URL? = { _ in nil }) -> URL? {
            LiveActionExecutor.resolveApp(named: name, in: [], explicitApps: [finder], bundleLookup: lookup)
        }
        #expect(resolve("Finder")?.resolvingSymlinksInPath() == finder.resolvingSymlinksInPath())
        #expect(resolve("finder")?.lastPathComponent == "Finder.app")             // case-insensitive
        #expect(resolve("System Events") == nil)                                   // same folder, not allowed
        #expect(resolve("test.finder", lookup: { _ in finder })?.lastPathComponent == "Finder.app")
        #expect(resolve("test.events", lookup: { _ in events }) == nil)            // bundle id outside the list
        #expect(resolve("Find") == nil)                                            // exact names only
    }

    @Test func theOnlyExplicitSystemAppIsFinder() {
        #expect(LiveActionExecutor.explicitSystemApps.map(\.path) == ["/System/Library/CoreServices/Finder.app"])
    }

    @Test func onThisMacFinderResolvesAndSystemEventsDoesNot() {
        // Real system paths (read only). Finder ships with every macOS.
        let resolve = { (name: String) in
            LiveActionExecutor.resolveApp(named: name, in: LiveActionExecutor.appDirectories,
                                          nestedIn: LiveActionExecutor.nestedAppRoots,
                                          explicitApps: LiveActionExecutor.explicitSystemApps)
        }
        #expect(resolve("Finder")?.path == "/System/Library/CoreServices/Finder.app")
        #expect(resolve("com.apple.finder")?.path == "/System/Library/CoreServices/Finder.app")
        #expect(resolve("System Events") == nil)
        #expect(resolve("com.apple.systemevents") == nil)
        #expect(resolve("Installer") == nil)
    }
}
