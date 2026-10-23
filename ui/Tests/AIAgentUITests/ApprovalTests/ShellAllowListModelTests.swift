import Foundation
import Testing
@testable import AIAgentApp

@MainActor
private final class FakeAllowList: ShellAllowListing {
    var commands: [String]
    var listError: Error?
    var removeError: Error?
    private(set) var removed: [String] = []

    init(_ commands: [String] = []) { self.commands = commands }

    func shellAllowList() async throws -> [String] {
        if let listError { throw listError }
        return commands
    }

    func shellAllowRemove(_ command: String) async throws {
        if let removeError { throw removeError }
        removed.append(command)
        commands.removeAll { $0 == command }
    }
}

@Test @MainActor func allowListShowsTheExactCommandsFromTheBackend() async {
    let service = FakeAllowList(["git status", "ls  -la   /tmp"])
    let model = ShellAllowListModel(service: service)
    await model.load()
    #expect(model.commands == ["git status", "ls  -la   /tmp"])   // verbatim, spacing kept
    #expect(model.state == .loaded)
}

@Test @MainActor func allowListRevokeSendsTheExactCommandAndRefreshes() async {
    let service = FakeAllowList(["git status", "ls -la"])
    let model = ShellAllowListModel(service: service)
    await model.load()

    await model.remove("git status")

    #expect(service.removed == ["git status"])
    #expect(model.commands == ["ls -la"])
    #expect(model.state == .loaded)
}

@Test @MainActor func allowListMethodNotFoundShowsUnavailable() async {
    let service = FakeAllowList()
    service.listError = IPCRequestError.backend(message: "Method not found: shell.allow_list", code: -32601)
    let model = ShellAllowListModel(service: service)
    await model.load()
    #expect(model.state == .unavailable)
    #expect(model.statusText == "Unavailable")
    #expect(model.commands.isEmpty)
}

@Test @MainActor func allowListMethodNotFoundOnRemoveShowsUnavailableToo() async {
    let service = FakeAllowList(["ls"])
    let model = ShellAllowListModel(service: service)
    await model.load()
    service.removeError = IPCRequestError.backend(message: "Method not found: shell.allow_remove", code: -32601)
    await model.remove("ls")
    #expect(model.state == .unavailable)
}

@Test @MainActor func allowListOtherErrorsAreShownNotHidden() async {
    let service = FakeAllowList()
    service.listError = IPCRequestError.notConnected
    let model = ShellAllowListModel(service: service)
    await model.load()
    guard case .failed(let message) = model.state else {
        Issue.record("expected .failed, got \(model.state)")
        return
    }
    #expect(!message.isEmpty)
    #expect(model.statusText != "Unavailable")
}

@Test @MainActor func allowListEmptyStateIsExplicit() async {
    let model = ShellAllowListModel(service: FakeAllowList())
    await model.load()
    #expect(model.state == .loaded)
    #expect(model.commands.isEmpty)
    #expect(model.statusText == "No commands are always allowed.")
}
