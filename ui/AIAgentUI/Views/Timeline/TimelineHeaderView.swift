//
//  TimelineHeaderView.swift
//  AIAgentUI
//
//  Redesign T02: the panel header (TimelinePanelv2.anatomy.md, 52 pt row):
//  status ring, session title, live status with timer, the context pill (opens
//  the Mode / Context / Connection popover) and More.
//

import SwiftUI

// MARK: - Ring

/// The brain mark in two rings (`ring(size, color, active)` in the logic). The
/// outer ring pulses (1.6 s) while running or waiting; still under Reduce Motion.
struct TimelineRing: View {
    let size: CGFloat
    let color: Color
    let isActive: Bool
    @ReducedMotion private var reduceMotion
    @State private var pulsing = false

    var body: some View {
        let inset = (size * 0.14).rounded()
        ZStack {
            Circle()
                .strokeBorder(color, lineWidth: 1.5)
                .scaleEffect(animates && pulsing ? 1.15 : 1)
                .opacity(animates && pulsing ? 0.7 : 0.35)
                // Only this ring animates; lifecycle updates carry no repeating
                // transaction into the hosting view's layout or its siblings.
                .animation(animates
                    ? .easeInOut(duration: 0.8).repeatForever(autoreverses: true) : nil,
                    value: pulsing)
            Circle()
                .strokeBorder(color, lineWidth: 1.2)
                .opacity(0.55)
                .padding(inset)
            Icon(.brain, size: (size * 0.55).rounded(), weight: .regular)
                .foregroundStyle(color)
        }
        .frame(width: size, height: size)
        .onAppear { startPulse() }
        .onChange(of: animates) { _, _ in startPulse() }
        .onDisappear { pulsing = false }
        .accessibilityHidden(true)
    }

    private var animates: Bool { isActive && !reduceMotion }

    private func startPulse() {
        pulsing = animates
    }
}

// MARK: - Header

/// Reads the live state and draws `TimelineHeaderBar`.
struct TimelineHeaderView<MoreMenu: View>: View {
    @ObservedObject var appState: AppState
    @ObservedObject var chatState: ChatState
    @ObservedObject var connectionState: ConnectionState
    @ObservedObject var recorder: TimelineRunRecorder
    @ObservedObject var permissionsManager: PermissionsManager
    @Binding var isContextPopoverOpen: Bool
    @ViewBuilder let moreMenu: () -> MoreMenu

    var body: some View {
        TimelineHeaderBar(
            title: title,
            status: headerStatus,
            contextLabel: TimelineContextSummary.shortLabel(paths: appState.droppedFilePaths),
            isContextPopoverOpen: $isContextPopoverOpen,
            leadingAccessory: {
                if !permissionsManager.allPermissionsGranted { PermissionIndicator() }
                // Session 6: this chat's usage so far.
                UsageTotalLabel(entry: UsageMeterStore.shared.chat(appState.activeSessionId))
            },
            moreMenu: moreMenu
        )
    }

    private var title: String {
        let session = appState.activeSessionTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        return session.isEmpty ? TimelineCopy.newSession : session
    }

    private var headerStatus: TimelineHeaderStatus {
        let ledger = recorder.ledger
        let lastAssistant = chatState.messageRows.last { $0.role == .assistant }
        return TimelineHeaderStatus.derive(
            status: chatState.status,
            isConnected: connectionState.isConnected,
            isCancelling: chatState.isCancellationInFlight,
            hasPendingApproval: TimelineLive.pendingApproval(
                toolCall: chatState.currentToolCall,
                isCancellationInFlight: chatState.isCancellationInFlight) != nil,
            currentTool: chatState.currentToolCall,
            liveRecord: ledger.liveRowID.flatMap { ledger.record(for: $0) },
            lastRecord: lastAssistant.flatMap { ledger.record(for: $0.id) }
        )
    }
}

/// The 52 pt header row, from plain values.
struct TimelineHeaderBar<Accessory: View, MoreMenu: View>: View {
    let title: String
    let status: TimelineHeaderStatus
    let contextLabel: String
    @Binding var isContextPopoverOpen: Bool
    @ViewBuilder var leadingAccessory: () -> Accessory
    @ViewBuilder var moreMenu: () -> MoreMenu

    @State private var pillHovering = false
    @Environment(\.staticSnapshotRendering) private var staticRendering
    #if os(macOS)
    @Environment(\.nativeWorkspace) private var nativeWorkspace
    #endif

    var body: some View {
        HStack(spacing: 10) {
            #if os(macOS)
            // The window's own close / minimise / zoom buttons sit here, centred in this
            // 52 pt row by `FloatingPanelController` (`TrafficLightLayout`, T13).
            if !nativeWorkspace { Color.clear.frame(width: 56, height: 12) }
            #endif

            TimelineRing(size: 28, color: TimelineColors.color(status.tone), isActive: status.isActive)

            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: title)
                    .font(.system(size: 14, weight: .semibold))
                    .tracking(-0.1)
                    .foregroundStyle(Theme.fg1)
                    .lineLimit(1)
                    .truncationMode(.tail)
                HStack(spacing: 6) {
                    Circle().fill(TimelineColors.color(status.tone)).frame(width: 6, height: 6)
                    Text(verbatim: status.label)
                        .font(.system(size: 11.5, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    timer
                        .font(.system(size: 11).monospacedDigit().monospaced())
                        .fixedSize()
                }
                .foregroundStyle(Theme.fg2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)

            leadingAccessory()

            contextPill

            if staticRendering {
                moreIcon
            } else {
                Menu {
                    moreMenu()
                } label: {
                    moreIcon
                }
                #if os(macOS)
                .menuStyle(.borderlessButton)
                #endif
                .menuIndicator(.hidden)
                .fixedSize()
                .help(TimelineCopy.more)
                .accessibilityLabel(Text(verbatim: "More"))
            }
        }
        .padding(EdgeInsets(top: 0, leading: 14, bottom: 0, trailing: 10))
        .frame(height: 52)
    }

    private var moreIcon: some View {
        Icon(.more, size: 16, weight: .medium)
            .foregroundStyle(Theme.fg2)
            .frame(width: 28, height: 28)
            .contentShape(RoundedRectangle(cornerRadius: 8))
    }

    @ViewBuilder
    private var timer: some View {
        if let start = status.timerStart {
            TimelineLiveTimer(start: start, minutes: status.timerIsMinutes)
        } else if let fixed = status.fixedTimer {
            Text(verbatim: fixed)
        }
    }

    private var contextPill: some View {
        Button { isContextPopoverOpen.toggle() } label: {
            HStack(spacing: 5) {
                Icon(.folder, size: 12, weight: .medium)
                    .foregroundStyle(Theme.accent)
                Text(verbatim: contextLabel)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.fg1)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: 84)
                    .fixedSize()
                Icon(.chevDown, size: 10, weight: .semibold)
                    .foregroundStyle(Theme.fg2)
            }
            .padding(EdgeInsets(top: 0, leading: 8, bottom: 0, trailing: 7))
            .frame(height: 26)
            .background(Capsule().fill(Theme.fg1.tint(pillHovering ? 10 : 5)))
            .overlay(Capsule().strokeBorder(Theme.glassStroke, lineWidth: Theme.Size.hairline))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .onHover { pillHovering = $0 }
        .accessibilityLabel(Text(verbatim: "Context, \(contextLabel)"))
    }
}

enum TimelineContextSummary {
    /// "No context", the one attached item's name, or "name +2".
    static func shortLabel(paths: [String]) -> String {
        guard let first = paths.first else { return TimelineCopy.noContext }
        let name = URL(fileURLWithPath: first).lastPathComponent
        return paths.count > 1 ? "\(name) +\(paths.count - 1)" : name
    }
}

// MARK: - Context popover

/// Mode, what's attached, and the connection (292 pt, top 48 / right 10).
struct TimelineContextPopover: View {
    @ObservedObject var appState: AppState
    @ObservedObject var connectionState: ConnectionState
    let onAddFiles: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            sectionTitle(TimelineCopy.mode)
            HStack(spacing: 8) {
                Icon(ComposerModeStyle.icon(appState.executionMode), size: 14, weight: .medium)
                    .foregroundStyle(Theme.accent)
                Text(verbatim: ComposerModeStyle.label(appState.executionMode))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.fg1)
                Spacer(minLength: 0)
                Text(verbatim: TimelineCopy.modeShortcuts)
                    .font(.system(size: 11, weight: .medium).monospaced())
                    .foregroundStyle(Theme.fg2)
            }
            .padding(EdgeInsets(top: 6, leading: 8, bottom: 6, trailing: 8))
            .accessibilityElement(children: .combine)

            divider
            sectionTitle(TimelineCopy.context)
            if appState.droppedFilePaths.isEmpty {
                Text(verbatim: TimelineCopy.nothingAttached)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.fg2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(EdgeInsets(top: 6, leading: 8, bottom: 6, trailing: 8))
            } else {
                ForEach(appState.droppedFilePaths, id: \.self) { path in
                    TimelineContextRow(path: path) { appState.removeDroppedFile(path: path) }
                }
            }
            TimelineAddContextRow(action: onAddFiles)

            divider
            sectionTitle(TimelineCopy.connection)
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 0, verticalSpacing: 6) {
                GridRow {
                    gridKey(TimelineCopy.agentHost)
                    HStack(spacing: 6) {
                        Circle()
                            .fill(connectionState.isConnected ? Theme.success : Theme.danger)
                            .frame(width: 6, height: 6)
                        Text(verbatim: (connectionState.isConnected ? TimelineCopy.connected : TimelineCopy.disconnected)
                             + " · " + TimelineCopy.localSocket)
                    }
                }
                GridRow {
                    gridKey(TimelineCopy.model)
                    Text(verbatim: appState.selectedModel.resolvedDisplayName)
                }
                GridRow {
                    gridKey(TimelineCopy.thinkingRow)
                    Text(verbatim: appState.deepThinkEnabled ? TimelineCopy.deepThink : TimelineCopy.standard)
                }
            }
            .font(.system(size: 12))
            .foregroundStyle(Theme.fg1)
            .padding(EdgeInsets(top: 4, leading: 8, bottom: 8, trailing: 8))
            .accessibilityElement(children: .combine)
        }
        .padding(6)
        .frame(width: 292)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(.regularMaterial)
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.inputBackground))
        )
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(Theme.depthFloatingStroke, lineWidth: Theme.Size.hairline))
        .themeShadow(.floating)
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.system(size: 10, weight: .semibold))
            .tracking(0.5)
            .textCase(.uppercase)
            .foregroundStyle(Theme.fg2)
            .padding(EdgeInsets(top: 8, leading: 8, bottom: 4, trailing: 8))
            .accessibilityAddTraits(.isHeader)
    }

    private func gridKey(_ text: String) -> some View {
        Text(verbatim: text)
            .foregroundStyle(Theme.fg2)
            .frame(width: 76, alignment: .leading)
    }

    private var divider: some View {
        Rectangle()
            .fill(Theme.glassStroke)
            .frame(height: Theme.Size.hairline)
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
    }
}

private struct TimelineContextRow: View {
    let path: String
    let onRemove: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            Icon(isFolder ? .folder : .file, size: 14, weight: .medium)
                .foregroundStyle(Theme.accent)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: URL(fileURLWithPath: path).lastPathComponent)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.fg1)
                    .lineLimit(1)
                Text(verbatim: TimelineFormat.shortPath(path))
                    .font(.system(size: 11).monospaced())
                    .foregroundStyle(Theme.fg2)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: onRemove) {
                Icon(.x, size: 12, weight: .medium)
                    .foregroundStyle(Theme.fg2)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: "\(ComposerCopy.remove) \(URL(fileURLWithPath: path).lastPathComponent)"))
        }
        .padding(EdgeInsets(top: 6, leading: 8, bottom: 6, trailing: 8))
        .background(RoundedRectangle(cornerRadius: 7).fill(hovering ? Theme.hoverBackground : Theme.clear))
        .onHover { hovering = $0 }
    }

    private var isFolder: Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }
}

private struct TimelineAddContextRow: View {
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Icon(.plus, size: 14, weight: .medium)
                Text(verbatim: TimelineCopy.addFileOrFolder)
                    .font(.system(size: 13, weight: .medium))
                Spacer(minLength: 0)
            }
            .foregroundStyle(TimelineColors.actionInk)
            .padding(EdgeInsets(top: 6, leading: 8, bottom: 6, trailing: 8))
            .background(RoundedRectangle(cornerRadius: 7).fill(hovering ? Theme.hoverBackground : Theme.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}
