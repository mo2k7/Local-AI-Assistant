//
//  ChatState.swift
//  AIAgentUI
//

import SwiftUI
import Combine

/// Manages high-frequency conversation state like text streaming, input, and message lists
/// to isolate MainPanelView layout re-evaluations.
@MainActor
final class ChatState: ObservableObject {
    static let shared = ChatState()

    /// Current text in the input field. Session 6: it lives in `ComposerDraft`, so a keystroke
    /// redraws the composer only, never every view that observes the chat (≈12 ms a keystroke).
    var currentInput: String {
        get { ComposerDraft.shared.text }
        set { if ComposerDraft.shared.text != newValue { ComposerDraft.shared.text = newValue } }
    }

    /// Live row models for the current conversation window.
    @Published var messageRows: [MessageRowModel] = []
    
    /// Accumulated streaming text for the current response. Session 6: not `@Published`: a
    /// token used to redraw every view observing the chat; the reply's row redraws itself.
    /// The few that follow it subscribe to `streamingTextPublisher`.
    var streamingText: String {
        get { streamingTextSubject.value }
        set { if streamingTextSubject.value != newValue { streamingTextSubject.send(newValue) } }
    }
    private let streamingTextSubject = CurrentValueSubject<String, Never>("")
    var streamingTextPublisher: AnyPublisher<String, Never> { streamingTextSubject.eraseToAnyPublisher() }

    /// Current agent operational status
    @Published var status: AgentStatus = .idle

    /// Human-readable detail for the current status.
    @Published var statusDetail: String = ""

    /// Current tool call being displayed
    @Published var lastResultUsage: ResultUsage?

    @Published var currentToolCall: ToolCall?

    /// Active browse policy notice for the current response lifecycle.
    @Published var activeBrowsePolicyNotice: BrowsePolicyNotice?

    /// Whether the tool call details are expanded
    @Published var isToolCallExpanded: Bool = true
    
    /// Pending destructive tool call awaiting explicit user confirmation.
    @Published var pendingDestructiveToolCall: ToolCall?

    /// Whether the one-time "Touch ID for sudo" setup sheet is up.
    @Published var isSudoSetupSheetPresented: Bool = false

    /// A request to focus the main composer (T08 Q5: notes' Ask). Read by `ComposerView`;
    /// it moves focus and the caret only, never the text.
    @Published private(set) var composerFocusRequest: ComposerFocusRequest?

    /// Focus the composer with the caret at `caretUTF16Offset` (nil = end of the text).
    func requestComposerFocus(caretUTF16Offset: Int? = nil) {
        composerFocusRequest = ComposerFocusRequest(caretUTF16Offset: caretUTF16Offset)
    }

    /// Whether a live cancel request is waiting for backend acknowledgement.
    @Published var isCancellationInFlight: Bool = false

    /// Whether older persisted messages exist above the loaded window.
    @Published var hasOlderMessages: Bool = false

    /// Whether newer persisted messages exist below the loaded window.
    @Published var hasNewerMessages: Bool = false

    /// Whether an older history page is currently being fetched.
    @Published var isLoadingOlderMessages: Bool = false

    private init() {}
}

/// The main composer's draft (Session 6): its own observable, so typing redraws the composer
/// and nothing else.
@MainActor
final class ComposerDraft: ObservableObject {
    static let shared = ComposerDraft()
    /// Both composer placements share the same draft and must submit it only once.
    @Published var isStartingBackgroundRun = false
    @Published var text: String = "" {
        didSet {
            guard text != oldValue else { return }
            if !text.isEmpty { ModelWarmup.shared.ownerIsTyping() }
            SpeculativePrep.shared.draftChanged(text)
        }
    }
    private init() {}
}

/// One composer focus request (`ChatState.requestComposerFocus`). Each request is new, so
/// asking twice for the same caret still focuses twice.
struct ComposerFocusRequest: Equatable, Sendable {
    let id = UUID()
    /// UTF-16 offset of the caret in the composer's text; nil = the end.
    let caretUTF16Offset: Int?
}
