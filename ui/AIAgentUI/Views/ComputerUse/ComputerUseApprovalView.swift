#if os(macOS)
import AppKit
import SwiftUI

/// Pending computer-use approvals, isolated from AppState / ChatState /
/// ConnectionState / UIThemeState so prompts never re-render the main panel.
@MainActor
final class ComputerUseApprovalModel: ObservableObject {
    @Published private(set) var queue: [ComputerUseApprovalRequest] = []
    var current: ComputerUseApprovalRequest? { queue.first }

    func enqueue(_ request: ComputerUseApprovalRequest) {
        guard !queue.contains(where: { $0.approvalId == request.approvalId }) else { return }
        queue.append(request)
    }

    @discardableResult
    func remove(_ approvalId: String) -> Bool {
        let before = queue.count
        queue.removeAll { $0.approvalId == approvalId }
        return queue.count != before
    }

    func removeAll() { queue.removeAll() }
}

/// Floating approval prompt that stays visible and clickable while the
/// presence overlay is up and the main panel is hidden. Sits ABOVE the
/// (click-through) overlay; never activates the app, so the window the agent
/// is driving keeps focus.
@MainActor
final class ComputerUseApprovalController {
    static let shared = ComputerUseApprovalController()

    let model = ComputerUseApprovalModel()
    private var panel: NSPanel?
    private var responders: [String: @MainActor (Bool) -> Void] = [:]

    /// Show `request`; `respond(approved)` is called at most once, when the user
    /// clicks Approve or Deny.
    func present(_ request: ComputerUseApprovalRequest, respond: @escaping @MainActor (Bool) -> Void) {
        responders[request.approvalId] = respond
        model.enqueue(request)
        showPanel()
    }

    /// Backend resolved it (answered, timed out, stopped) — just dismiss.
    func dismiss(approvalId: String) {
        responders[approvalId] = nil
        model.remove(approvalId)
        if model.queue.isEmpty { hidePanel() }
    }

    /// Kill switch / session end. The backend denies anything still pending.
    func dismissAll() {
        responders.removeAll()
        model.removeAll()
        hidePanel()
    }

    fileprivate func answer(_ approvalId: String, approved: Bool) {
        let respond = responders.removeValue(forKey: approvalId)
        model.remove(approvalId)
        if model.queue.isEmpty { hidePanel() }
        respond?(approved)
    }

    private func showPanel() {
        if let panel { panel.orderFrontRegardless(); return }
        guard let screen = NSScreen.main else { return }
        let size = NSSize(width: 520, height: 340)
        let frame = NSRect(
            x: screen.visibleFrame.midX - size.width / 2,
            y: screen.visibleFrame.maxY - size.height - 48,
            width: size.width, height: size.height
        )
        let p = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        // Above the presence overlay (.floating) and normal windows.
        p.level = .statusBar
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.ignoresMouseEvents = false
        p.hidesOnDeactivate = false
        p.isMovableByWindowBackground = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        p.contentView = FirstMouseHostingView(
            rootView: ComputerUseApprovalView(model: model) { [weak self] id, approved in
                self?.answer(id, approved: approved)
            }
        )
        p.orderFrontRegardless()
        panel = p
    }

    private func hidePanel() {
        panel?.orderOut(nil)
    }
}

/// Lets the first click on a non-key, non-activating panel hit the buttons.
private final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

struct ComputerUseApprovalView: View {
    @ObservedObject var model: ComputerUseApprovalModel
    let onAnswer: @MainActor (String, Bool) -> Void

    var body: some View {
        Group {
            if let request = model.current {
                card(request)
                    .id(request.approvalId)
            } else {
                Color.clear
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder
    private func card(_ request: ComputerUseApprovalRequest) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: request.isTask ? "cursorarrow.click.2" : "exclamationmark.shield.fill")
                    .foregroundStyle(request.isTask ? Color.accentColor : Color.orange)
                Text(request.headline).font(.headline)
                Spacer()
                if model.queue.count > 1 {
                    Text("+\(model.queue.count - 1) more").font(.caption).foregroundStyle(.secondary)
                }
            }

            Text(request.summaryLabel).font(.caption.bold()).foregroundStyle(.secondary)
            ScrollView {
                Text(request.summary.isEmpty ? "(empty)" : request.summary)
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
            }
            .frame(maxHeight: 120)
            .background(Color.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 6))

            if let note = request.permissionNote {
                Label {
                    Text(note).font(.callout)
                } icon: {
                    Image(systemName: "lock.shield").foregroundStyle(.secondary)
                }
            }

            ForEach(Array(request.safety.enumerated()), id: \.offset) { _, note in
                Label {
                    Text(note.explanation.isEmpty ? "Gemini safety check: \(note.decision)" : note.explanation)
                        .font(.callout)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
            }

            HStack {
                Text(footer(request)).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Deny", role: .cancel) { onAnswer(request.approvalId, false) }
                Button("Approve") { onAnswer(request.approvalId, true) }
                    .buttonStyle(.borderedProminent)
                    .tint(request.isShellCommand || request.hasSafetyDecision ? .orange : .accentColor)
            }
        }
        .padding(16)
        .frame(width: 520)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(request.isTask ? Color.accentColor.opacity(0.5) : Color.orange.opacity(0.7),
                              lineWidth: 1.5)
        )
    }

    private func footer(_ request: ComputerUseApprovalRequest) -> String {
        var parts: [String] = []
        if let t = request.timeoutSeconds, t > 0 { parts.append("Auto-denies in \(Int(t))s") }
        parts.append("⌘⌥Esc stops everything")
        return parts.joined(separator: " · ")
    }
}
#endif
