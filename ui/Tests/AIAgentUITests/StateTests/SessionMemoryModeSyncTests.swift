import Foundation
import Testing
@testable import AIAgentApp

@Test
func shouldApplyRemoteSessionMemoryModeWithoutPendingUpdate() {
    #expect(
        AppState.shouldApplyRemoteSessionMemoryMode(
            localMode: .ephemeral,
            remoteMode: .on,
            pendingDesiredMode: nil
        )
    )
}

@Test
func shouldNotApplyRemoteSessionMemoryModeWhenPendingDesiredDiffers() {
    #expect(
        AppState.shouldApplyRemoteSessionMemoryMode(
            localMode: .ephemeral,
            remoteMode: .on,
            pendingDesiredMode: .ephemeral
        ) == false
    )
}

@Test
func shouldApplyRemoteSessionMemoryModeWhenPendingDesiredMatchesRemote() {
    #expect(
        AppState.shouldApplyRemoteSessionMemoryMode(
            localMode: .off,
            remoteMode: .ephemeral,
            pendingDesiredMode: .ephemeral
        )
    )
}

@Test
func shouldSkipRemoteApplyWhenModesAlreadyMatch() {
    #expect(
        AppState.shouldApplyRemoteSessionMemoryMode(
            localMode: .on,
            remoteMode: .on,
            pendingDesiredMode: nil
        ) == false
    )
}


@Test func conversationFirstMemoryControlsMapToWireModes() {
    #expect(SessionMemoryMode.on.keepsConversation)
    #expect(SessionMemoryMode.on.remembersAcrossConversations)
    #expect(SessionMemoryMode.ephemeral.keepsConversation)
    #expect(!SessionMemoryMode.ephemeral.remembersAcrossConversations)
    #expect(!SessionMemoryMode.off.keepsConversation)
    #expect(SessionMemoryMode.on.retainingConversation(false) == .off)
    #expect(SessionMemoryMode.off.retainingConversation(true) == .ephemeral)
    #expect(SessionMemoryMode.off.rememberingAcrossConversations(true) == .on)
    #expect(SessionMemoryMode.on.rememberingAcrossConversations(false) == .ephemeral)
    #expect(SessionMemoryMode.off.rememberingAcrossConversations(false) == .off)
}

@Test @MainActor
func temporaryConversationTextNeverEntersSerializedBootstrap() throws {
    let retained = MessageRowModel(role: .user, content: "Retained earlier history")
    let temporary = MessageRowModel(role: .user, content: "TEMPORARY_SENTINEL_DO_NOT_SAVE")
    var excludedIDs = Set<UUID>()
    let previous = [PersistedConversationMessage(from: retained)]
    let snapshot = AppState.retainedConversationMessages(
        rows: [retained, temporary], previous: previous, mode: .off, excludedIDs: &excludedIDs
    )
    let encoded = String(decoding: try JSONEncoder().encode(snapshot), as: UTF8.self)
    #expect(encoded.contains("Retained earlier history"))
    #expect(!encoded.contains("TEMPORARY_SENTINEL_DO_NOT_SAVE"))
}

@Test @MainActor
func reenablingRetentionDoesNotSaveEarlierTemporaryRows() throws {
    let retained = MessageRowModel(role: .user, content: "Retained earlier history")
    let temporary = MessageRowModel(role: .assistant, content: "TEMPORARY_SENTINEL_DO_NOT_SAVE")
    let future = MessageRowModel(role: .user, content: "New retained turn")
    var excludedIDs = Set<UUID>()
    let frozen = AppState.retainedConversationMessages(
        rows: [retained, temporary], previous: [PersistedConversationMessage(from: retained)],
        mode: .off, excludedIDs: &excludedIDs
    )
    let resumed = AppState.retainedConversationMessages(
        rows: [retained, temporary, future], previous: frozen,
        mode: .ephemeral, excludedIDs: &excludedIDs
    )
    let encoded = String(decoding: try JSONEncoder().encode(resumed), as: UTF8.self)
    #expect(encoded.contains("Retained earlier history"))
    #expect(encoded.contains("New retained turn"))
    #expect(!encoded.contains("TEMPORARY_SENTINEL_DO_NOT_SAVE"))
}

@Test @MainActor
func switchingOffDuringStreamingFreezesOnlyThePreviouslyRetainedPrefix() throws {
    let response = MessageRowModel(role: .assistant, content: "Already retained prefix", isStreaming: true)
    let previous = [PersistedConversationMessage(from: response)]
    var excludedIDs = Set<UUID>()
    response.appendContent(" TEMPORARY_STREAM_SENTINEL")
    let frozen = AppState.retainedConversationMessages(
        rows: [response], previous: previous, mode: .off, excludedIDs: &excludedIDs
    )
    response.isStreaming = false
    let resumed = AppState.retainedConversationMessages(
        rows: [response], previous: frozen, mode: .on, excludedIDs: &excludedIDs
    )
    let encoded = String(decoding: try JSONEncoder().encode(resumed), as: UTF8.self)
    #expect(encoded.contains("Already retained prefix"))
    #expect(!encoded.contains("TEMPORARY_STREAM_SENTINEL"))
}

@Test @MainActor
func temporaryStreamingPlaceholderRemainsPrivateAfterRetentionIsEnabled() throws {
    let response = MessageRowModel(role: .assistant, content: "", isStreaming: true)
    var excludedIDs = Set<UUID>()
    let previous = AppState.retainedConversationMessages(
        rows: [response], previous: [], mode: .off, excludedIDs: &excludedIDs
    )
    response.appendContent("TEMPORARY_PLACEHOLDER_SENTINEL")
    response.isStreaming = false
    let resumed = AppState.retainedConversationMessages(
        rows: [response], previous: previous, mode: .on, excludedIDs: &excludedIDs
    )
    let encoded = String(decoding: try JSONEncoder().encode(resumed), as: UTF8.self)
    #expect(!encoded.contains("TEMPORARY_PLACEHOLDER_SENTINEL"))
    #expect(resumed.isEmpty)
}

@Test @MainActor
func deletedConversationWindowsNeverEnterSerializedBootstrap() throws {
    func window(_ sessionID: String, _ text: String) -> PersistedConversationWindow {
        PersistedConversationWindow(
            sessionId: sessionID,
            messages: [PersistedConversationMessage(from: MessageRowModel(role: .user, content: text))],
            hasOlder: false, hasNewer: false, oldestTurnIndex: nil, newestTurnIndex: nil,
            updatedAt: 1
        )
    }
    let windows = [
        window("retained-then-off", "Existing retained history"),
        window("deleted-conversation", "DELETED_CONVERSATION_SENTINEL")
    ]
    let retained = AppState.retainedConversationWindows(windows, sessionIDs: ["retained-then-off"])
    let encoded = String(decoding: try JSONEncoder().encode(retained), as: UTF8.self)
    #expect(encoded.contains("Existing retained history"))
    #expect(!encoded.contains("DELETED_CONVERSATION_SENTINEL"))
    #expect(retained.map(\.sessionId) == ["retained-then-off"])
}
