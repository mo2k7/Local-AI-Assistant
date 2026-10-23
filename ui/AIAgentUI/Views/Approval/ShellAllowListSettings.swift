//
//  ShellAllowListSettings.swift
//  AIAgentUI
//
//  Settings list of the shell commands the owner chose "Always allow" for.
//  Each entry is one exact command; revoking removes only that command.
//  The backend handlers (`shell.allow_list`, `shell.allow_remove`) arrive in a
//  later task, so "method not found" shows as "Unavailable", not as an error.
//

import Combine
import Foundation
import SwiftUI

@MainActor
protocol ShellAllowListing: AnyObject {
    func shellAllowList() async throws -> [String]
    func shellAllowRemove(_ command: String) async throws
}

extension IPCClient: ShellAllowListing {}

@MainActor
final class ShellAllowListModel: ObservableObject {
    enum State: Equatable {
        case idle
        case loading
        case loaded
        case unavailable
        case failed(String)
    }

    @Published private(set) var commands: [String] = []
    @Published private(set) var state: State = .idle
    private let service: ShellAllowListing

    init(service: ShellAllowListing) {
        self.service = service
    }

    var statusText: String? {
        switch state {
        case .idle, .loading: return nil
        case .loaded: return commands.isEmpty ? "No commands are always allowed." : nil
        case .unavailable: return "Unavailable"
        case .failed(let message): return message
        }
    }

    func load() async {
        state = .loading
        do {
            commands = try await service.shellAllowList()
            state = .loaded
        } catch {
            commands = []
            state = Self.state(for: error)
        }
    }

    /// Revokes exactly `command`, then re-reads the list from the backend.
    func remove(_ command: String) async {
        do {
            try await service.shellAllowRemove(command)
        } catch {
            state = Self.state(for: error)
            return
        }
        await load()
    }

    private static func state(for error: Error) -> State {
        if case IPCRequestError.backend(let message, let code) = error,
           code == -32601 || message.localizedCaseInsensitiveContains("method not found") {
            return .unavailable
        }
        return .failed(error.localizedDescription)
    }
}

/// The rows (no container): embed inside a settings card or a `List` section.
struct ShellAllowListRows: View {
    @StateObject private var model: ShellAllowListModel

    init(service: ShellAllowListing) {
        _model = StateObject(wrappedValue: ShellAllowListModel(service: service))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: ThemeConstants.spacingS) {
            ForEach(Array(model.commands.enumerated()), id: \.offset) { _, command in
                HStack(alignment: .firstTextBaseline, spacing: ThemeConstants.spacingS) {
                    Text(verbatim: command)
                        .font(.system(size: 12, design: .monospaced))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("Revoke", role: .destructive) {
                        Task { await model.remove(command) }
                    }
                    .accessibilityIdentifier("shellAllow.revoke")
                }
            }
            if let status = model.statusText {
                Text(verbatim: status)
                    .font(.caption)
                    .foregroundColor(.textSecondary)
                    .accessibilityIdentifier("shellAllow.status")
            }
        }
        .task { await model.load() }
    }
}
