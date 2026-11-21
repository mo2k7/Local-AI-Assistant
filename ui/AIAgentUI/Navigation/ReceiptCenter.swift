//
//  ReceiptCenter.swift
//  AIAgentUI
//
//  Redesign T13 (integration) for T10's task receipt.
//
//  - `RunEvent.finished(receipt)` → the receipt is shown at the end of its run in the
//    timeline (`TimelineReceiptSlot`) and, when the panel is hidden, posted once as a
//    notification (`ReceiptNotifier`, which never requests permission).
//  - The receipt's actions are wired to the app's existing paths (`actions(for:)`).
//  - The backend's receipt (`task.receipt`, BACKEND.md R5) arrives when its task finishes
//    (`TaskEventRouter` → `fetchFinished`); a failed fetch shows nothing made up.
//  - Undo goes through `Journal` and the authenticated backend (C9): Swift
//    never moves a file back.
//  - Export writes only the file the owner picks in a save panel.
//

import Combine
import Foundation
import SwiftUI
#if os(macOS)
import AppKit
import UniformTypeIdentifiers
#endif

@MainActor
final class ReceiptCenter: ObservableObject {
    static let shared = ReceiptCenter()

    /// Receipts by id, newest last in `order`.
    @Published private(set) var receipts: [UUID: TaskReceipt] = [:]
    let historyUpdates = PassthroughSubject<TaskReceipt, Never>()
    /// The run (its owner message row id) each receipt ends.
    @Published private(set) var receiptForRun: [UUID: UUID] = [:]
    private var order: [UUID] = []
    private static let capacity = 32
    /// The run row each task started under (`task.started`), so its receipt lands on its own run.
    private var activeTaskOrder: [UUID] = []
    private var openGeneration = 0
    private var runRowForTask: [UUID: UUID] = [:]

    /// The backend's tasks (seams for tests).
    var service: @MainActor () -> (any TaskListing)? = { AppState.shared.taskService }
    var deliverFinished: @MainActor (TaskReceipt) -> Void = { receipt in
        AppState.shared.runEventStream?.yield(.finished(receipt))
    }

    /// The app's journal (read model; undo is the backend's, C9).
    let journal = Journal(undoBackend: LiveUndoBackend(service: { AppState.shared.receiptUndoService }))

    #if os(macOS)
    /// Posts when the panel is hidden. Never requests notification permission (T12 does).
    lazy var notifier = ReceiptNotifier.live(isPanelHidden: { !FloatingPanelController.shared.isVisible })
    #endif

    init() {}

    // MARK: Events

    /// A task started under the run row the owner just sent (`task.started`).
    func noteTaskStarted(taskID: UUID, runRowID: UUID?) {
        guard let runRowID else { return }
        if runRowForTask[taskID] == nil { activeTaskOrder.append(taskID) }
        runRowForTask[taskID] = runRowID
        if activeTaskOrder.count > 256 { runRowForTask[activeTaskOrder.removeFirst()] = nil }
    }

    /// A task finished: fetch the backend's receipt and hand it to the run's event stream (it
    /// comes back through `RunEvent.finished` → `taskFinished`). Nothing on failure.
    func fetchFinished(taskID: UUID) async {
        guard let receipt = await fetch(taskID) else { return }
        deliverFinished(receipt)
    }

    /// Fetches the receipt again (an amended task, or after an undo) and keeps it.
    func refresh(_ taskID: UUID) async {
        guard let receipt = await fetch(taskID) else { return }
        store(receipt)
    }

    /// Opens a task's receipt in the window, fetching it when it isn't here yet.
    func openReceipt(taskID: UUID, state: ReceiptViewState = .init()) async {
        cancelPendingOpen()
        let generation = openGeneration
        var found = receipts[taskID]
        if found == nil, let fetched = await fetch(taskID) {
            store(fetched)
            found = receipts[taskID]
        }
        guard generation == openGeneration else { return }
        if let found, found.id == taskID {
            AppNavigation.shared.openReceiptWindow(found, state: state)
        } else {
            let history = TaskHistoryStore.shared
            AppNavigation.shared.openReceiptWindow(history.selectedReceipt)
            history.failedOpen = .init(taskID: taskID, state: state)
        }
    }

    func cancelPendingOpen() {
        openGeneration += 1
    }

    private func fetch(_ taskID: UUID) async -> TaskReceipt? {
        guard let service = service(),
              let wire = try? await service.taskReceipt(taskID: WireID.hex(taskID, prefix: "task-"), checkUndo: false),
              WireID.uuid(wire.taskID, prefix: "task-") == taskID
        else { return nil }
        return ReceiptWireMapper.receipt(wire, builder: ReceiptBuilder())
    }

    /// A task finished with a journal-built receipt (`RunEvent.finished`).
    func taskFinished(_ receipt: TaskReceipt) {
        store(receipt)
        if let run = runRowForTask.removeValue(forKey: receipt.id) {
            activeTaskOrder.removeAll { $0 == receipt.id }
            receiptForRun[run] = receipt.id
        }
        #if os(macOS)
        if let current = receipts[receipt.id] {
            let notifier = notifier
            Task { @MainActor in await notifier.taskFinished(current) }
        }
        #endif
    }

    func receipt(forRun runRowID: UUID?) -> TaskReceipt? {
        guard let runRowID, let id = receiptForRun[runRowID] else { return nil }
        return receipts[id]
    }

    func receipt(id: UUID) -> TaskReceipt? { receipts[id] }

    /// The receipt a notification identifier (`com.aiagent.receipt.<uuid>`) names.
    func receipt(forNotificationIdentifier identifier: String) -> TaskReceipt? {
        let prefix = ReceiptNotifier.notificationCategory + "."
        guard identifier.hasPrefix(prefix), let id = UUID(uuidString: String(identifier.dropFirst(prefix.count)))
        else { return nil }
        return receipts[id]
    }

    // MARK: Actions

    /// Every receipt action, wired to the app's existing paths. `placement` decides which
    /// controls apply (the window has no "open window" button).
    func actions(for receipt: TaskReceipt, placement: ReceiptPlacement) -> ReceiptActions {
        let title = receipt.title
        var actions = ReceiptActions()
        // No re-run IPC exists: the prompt goes back into the composer and the owner sends it
        // (as the timeline's Run Again does). Nothing starts on its own, so it returns false.
        actions.wayForward = { _ in Self.refillComposer(with: title) }
        actions.openInTerminal = { AppNavigation.shared.openTerminal(selectingRun: $0) }
        actions.openCreated = { item in Self.openCreated(item) }
        actions.shareExport = { kind, text in await Self.shareExport(kind, text) }
        actions.undoCompleted = { [weak self] updated in self?.store(updated) }
        if placement == .window {
            actions.selectWindowTab = { tab in Self.selectWindowTab(tab) }
            actions.selectHistoryItem = { id in Task { await ReceiptCenter.shared.openReceipt(taskID: id) } }
        } else {
            actions.openWindow = { AppNavigation.shared.openReceiptWindow(receipt) }
        }
        // `dismiss` is the notification card's, which the app doesn't show (the system
        // notification covers a hidden panel).
        return actions
    }

    private static func refillComposer(with prompt: String) -> Bool {
        let chat = ChatState.shared
        if chat.currentInput.isEmpty { chat.currentInput = prompt }
        #if os(macOS)
        FloatingPanelController.shared.show()
        #endif
        return false
    }

    private static func selectWindowTab(_ tab: ReceiptWindowTab) {
        switch tab {
        case .timeline: AppNavigation.shared.openFullWindow(tab: .timeline)
        case .terminal: AppNavigation.shared.openFullWindow(tab: .terminal)
        case .receipt: break
        }
    }

    private func store(_ receipt: TaskReceipt) {
        // Completion, refresh and undo replies travel independently. The host's
        // undone count and final undone outcome can only advance for a task.
        if let previous = receipts[receipt.id],
           (previous.outcome == .undone && receipt.outcome != .undone ||
            (previous.counts?.undone ?? 0) > (receipt.counts?.undone ?? 0)) { return }
        if receipts[receipt.id] == nil { order.append(receipt.id) }
        receipts[receipt.id] = receipt
        historyUpdates.send(receipt)
        while order.count > Self.capacity {
            let dropped = order.removeFirst()
            receipts[dropped] = nil
            receiptForRun = receiptForRun.filter { $0.value != dropped }
        }
    }

    // MARK: Created › Open

    static func openCreated(_ item: CreatedItem) {
        #if os(macOS)
        switch item.kind {
        case .note:
            if case .note(let id, let session)? = item.ref {
                NotesPanelController.shared.show(selectingNote: id, in: session)
            }
        case .file, .folder:
            // Reveal only (read-only): nothing is opened, run or moved. The backend's path for
            // the change when it gave one (absolute and still there), else its folder.
            if case .path(let path, _)? = item.ref, path.hasPrefix("/"), FileManager.default.fileExists(atPath: path) {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                return
            }
            let path = (item.location as NSString).expandingTildeInPath
            guard path.hasPrefix("/") else { return }
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
        }
        #endif
    }

    // MARK: Share and Export

    /// Markdown / PDF go to the file the owner picks in a save panel (never a fixed path);
    /// Share hands the summary to the system share sheet. Returns the confirmation line, or
    /// nil when cancelled.
    static func shareExport(_ kind: ReceiptShareKind, _ text: ReceiptExportText) async -> String? {
        #if os(macOS)
        switch kind {
        case .copySummary:
            return nil                      // done in place by the receipt
        case .exportMarkdown:
            guard let url = savePanelURL(name: text.suggestedName, type: .init(filenameExtension: "md") ?? .plainText)
            else { return nil }
            do {
                try Data(text.markdown.utf8).write(to: url, options: .atomic)
                return "Saved \(url.lastPathComponent) to \(displayFolder(url))."
            } catch {
                return "Couldn’t save the receipt: \(error.localizedDescription)"
            }
        case .exportPDF:
            guard let url = savePanelURL(name: text.suggestedName, type: .pdf) else { return nil }
            do {
                try pdfData(for: text.markdown).write(to: url, options: .atomic)
                return "Saved \(url.lastPathComponent) to \(displayFolder(url))."
            } catch {
                return "Couldn’t save the receipt: \(error.localizedDescription)"
            }
        case .share:
            guard let view = NSApp.keyWindow?.contentView else { return nil }
            let picker = NSSharingServicePicker(items: [text.summary])
            picker.show(relativeTo: CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1),
                        of: view, preferredEdge: .minY)
            return nil
        }
        #else
        return nil
        #endif
    }

    #if os(macOS)
    private static func savePanelURL(name: String, type: UTType) -> URL? {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [type]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = name
        return panel.runModal() == .OK ? panel.url : nil
    }

    private static func displayFolder(_ url: URL) -> String {
        let folder = url.deletingLastPathComponent().path
        let home = NSHomeDirectory()
        return folder.hasPrefix(home) ? "~" + folder.dropFirst(home.count) : folder
    }

    /// A simple one-column PDF of the receipt's text.
    static func pdfData(for text: String) -> Data {
        let width: CGFloat = 540
        let view = NSTextView(frame: CGRect(x: 0, y: 0, width: width, height: 10))
        view.string = text
        view.font = NSFont.systemFont(ofSize: 11)
        view.textContainerInset = NSSize(width: 36, height: 36)
        view.isVerticallyResizable = true
        view.sizeToFit()
        if let container = view.textContainer, let manager = view.layoutManager {
            manager.ensureLayout(for: container)
            let used = manager.usedRect(for: container)
            view.setFrameSize(NSSize(width: width, height: used.height + 72))
        }
        return view.dataWithPDF(inside: view.bounds)
    }
    #endif
}
