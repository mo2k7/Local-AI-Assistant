//
//  FloatingSearchBar.swift
//  AIAgentUI
//
//  Expandable floating search interface that replaces the bubble when tapped.
//  Provides a text input, streaming response area, compact tool call chips,
//  and action pill buttons. Uses the project's LiquidGlass style and
//  BlueTheme colors for visual consistency. Designed for Spotlight-quality UX.
//

#if os(iOS)

import SwiftUI

/// Expandable floating search interface for the agent overlay.
struct FloatingSearchBar: View {
    @ObservedObject var state: FloatingSearchState
    @FocusState private var isTextFieldFocused: Bool
    @State private var showRecents: Bool = false
    @State private var sendButtonScale: CGFloat = 1.0

    private let horizontalPadding: CGFloat = ThemeConstants.spacingL
    private let cardCornerRadius: CGFloat = ThemeConstants.cornerRadiusLarge

    var body: some View {
        GeometryReader { geometry in
            let maxHeight = geometry.size.height * 0.70
            let barWidth = geometry.size.width - (horizontalPadding * 2)

            VStack(spacing: 0) {
                // Drag handle
                dragHandle

                // Search input row
                searchInputRow

                // Recent queries (shown when focused with empty query)
                if showRecents && !state.recentQueries.isEmpty && query.isEmpty {
                    recentQueriesSection
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }

                // Tool call chips (compact, single-line each)
                if !state.toolCalls.isEmpty {
                    toolChipsSection
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }

                // Error message
                if let error = state.errorMessage {
                    errorRow(error)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }

                // Streaming response
                if !state.streamedResponse.isEmpty {
                    responseSection
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }

                // Action bar (when result is ready)
                if state.hasResult && !state.streamedResponse.isEmpty {
                    actionBar
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
            }
            .frame(width: barWidth)
            .frame(maxHeight: maxHeight)
            .fixedSize(horizontal: false, vertical: true)
            .background(.ultraThinMaterial)
            .background(
                LinearGradient.glassGradient
            )
            .clipShape(RoundedRectangle(cornerRadius: cardCornerRadius))
            .overlay(
                RoundedRectangle(cornerRadius: cardCornerRadius)
                    .stroke(Color.glassStroke.opacity(0.5), lineWidth: 1)
            )
            .shadow(
                color: Color.black.opacity(0.22),
                radius: 20,
                x: 0,
                y: 10
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(.horizontal, horizontalPadding)
            .padding(.top, geometry.safeAreaInsets.top + 16)
            .ignoresSafeArea(.container, edges: .top)
            .onAppear {
                showRecents = true
                // Delay focus slightly to allow spring animation to settle
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    isTextFieldFocused = true
                }
            }
            .onChange(of: isTextFieldFocused) { _, focused in
                withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                    showRecents = focused
                }
            }
            .onChange(of: state.isExecuting) { _, executing in
                if executing {
                    // Dismiss keyboard when execution starts
                    isTextFieldFocused = false
                }
            }
        }
    }

    // MARK: - Query binding

    private var query: String {
        state.query
    }

    /// True when the search card is floating without a dim backdrop
    /// (during execution or viewing results). Show a close button since
    /// there's no tap-to-dismiss dim area.
    private var isFloatingMode: Bool {
        state.isExecuting || state.hasResult
    }

    // MARK: - Drag Handle

    private var dragHandle: some View {
        HStack(spacing: 0) {
            Spacer()

            RoundedRectangle(cornerRadius: 2.5)
                .fill(Color.textTertiary.opacity(0.35))
                .frame(width: 36, height: 5)

            Spacer()

            // Close button — visible in floating mode (no dim overlay to tap-dismiss)
            if isFloatingMode {
                Button {
                    isTextFieldFocused = false
                    state.collapse()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(Color.textTertiary)
                }
                .buttonStyle(.plain)
                .padding(.trailing, ThemeConstants.spacingM)
            }
        }
        .padding(.top, 10)
        .padding(.bottom, 6)
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 20, coordinateSpace: .global)
                .onEnded { value in
                    if value.translation.height > 60 {
                        isTextFieldFocused = false
                        state.collapse()
                    }
                }
        )
    }

    // MARK: - Search Input

    private var searchInputRow: some View {
        HStack(spacing: ThemeConstants.spacingS + 2) {
            // Leading magnifying glass glyph (SF Symbol, tints on focus)
            Image(systemName: "magnifyingglass")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(isTextFieldFocused ? Color.primaryBlue : Color.textTertiary)
                .animation(.smooth(duration: 0.15), value: isTextFieldFocused)

            TextField("Ask anything...", text: $state.query)
                .textFieldStyle(.plain)
                .font(.body)
                .foregroundColor(.textPrimary)
                .focused($isTextFieldFocused)
                .submitLabel(.send)
                .onSubmit {
                    submitQuery()
                }

            if state.isExecuting {
                Button {
                    state.cancelExecution()
                } label: {
                    Image(systemName: "stop.circle.fill")
                        .font(.system(size: 30, weight: .regular))
                        .foregroundStyle(Color.danger)
                }
                .buttonStyle(.plain)
                .frame(width: 36, height: 36)
            } else {
                Button {
                    withAnimation(.snappy(duration: 0.15)) {
                        sendButtonScale = 0.88
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                        withAnimation(.smooth(duration: 0.25)) {
                            sendButtonScale = 1.0
                        }
                    }
                    submitQuery()
                } label: {
                    Image(systemName: "arrow.up")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 30, height: 30)
                        .background(
                            Circle()
                                .fill(
                                    state.canSubmit
                                        ? Color.primaryBlue
                                        : Color.textTertiary.opacity(0.3)
                                )
                        )
                }
                .buttonStyle(.plain)
                .scaleEffect(sendButtonScale)
                .disabled(!state.canSubmit)
                .frame(width: 36, height: 36)
            }
        }
        .padding(.horizontal, ThemeConstants.spacingM)
        .padding(.vertical, ThemeConstants.spacingS)
        .background(
            RoundedRectangle(cornerRadius: ThemeConstants.cornerRadiusMedium, style: .continuous)
                .fill(.thinMaterial)
        )
        .overlay(
            RoundedRectangle(cornerRadius: ThemeConstants.cornerRadiusMedium, style: .continuous)
                .stroke(
                    isTextFieldFocused ? Color.primaryBlue.opacity(0.52) : Color.glassStroke.opacity(0.5),
                    lineWidth: isTextFieldFocused ? 2 : 0.5
                )
        )
        .animation(.smooth(duration: 0.15), value: isTextFieldFocused)
        .padding(.horizontal, ThemeConstants.spacingM)
        .padding(.bottom, ThemeConstants.spacingXS)
    }

    // MARK: - Recent Queries

    private var recentQueriesSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            Divider()
                .padding(.horizontal, ThemeConstants.spacingM)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(state.recentQueries, id: \.self) { recentQuery in
                        Button {
                            state.query = recentQuery
                            showRecents = false
                        } label: {
                            HStack(spacing: ThemeConstants.spacingS) {
                                Image(systemName: "clock.arrow.circlepath")
                                    .font(.caption)
                                    .foregroundStyle(Color.textTertiary)
                                    .frame(width: 20)

                                Text(recentQuery)
                                    .font(.subheadline)
                                    .foregroundStyle(Color.textSecondary)
                                    .lineLimit(1)

                                Spacer()
                            }
                            .padding(.horizontal, ThemeConstants.spacingL)
                            .padding(.vertical, ThemeConstants.spacingS + 2)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .frame(maxHeight: 200)
        }
    }

    // MARK: - Tool Chips (compact single-line)

    private var toolChipsSection: some View {
        VStack(spacing: 4) {
            Divider()
                .padding(.horizontal, ThemeConstants.spacingM)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(state.toolCalls) { toolCall in
                        toolChip(toolCall)
                    }
                }
                .padding(.horizontal, ThemeConstants.spacingM)
                .padding(.vertical, 6)
            }
        }
    }

    private func toolChip(_ toolCall: FloatingToolCall) -> some View {
        // Map the floating tool-call lifecycle onto the shared
        // `StatusPill` component so this chip speaks the same visual
        // language as the macOS panel's message list.
        StatusPill(
            kind: toolChipKind(toolCall.status),
            label: toolCallDisplayName(toolCall.name)
        )
    }

    private func toolChipKind(_ status: FloatingToolCall.ToolCallStatus) -> StatusPillKind {
        switch status {
        case .pending:   return .thinking
        case .executing: return .tool
        case .success:   return .complete
        case .failed:    return .error
        }
    }

    private func toolCallDisplayName(_ name: String) -> String {
        // Keep the raw snake_case name for compact display
        name.replacingOccurrences(of: "_", with: " ")
    }

    // MARK: - Error

    private func errorRow(_ message: String) -> some View {
        HStack(spacing: ThemeConstants.spacingS) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.subheadline)
                .foregroundStyle(Color.danger)

            Text(message)
                .font(.caption)
                .foregroundStyle(Color.danger)
                .lineLimit(3)

            Spacer()

            Button {
                state.errorMessage = nil
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.callout)
                    .foregroundStyle(Color.textTertiary)
            }
            .buttonStyle(.plain)
            .frame(width: 44, height: 44)
        }
        .padding(.horizontal, ThemeConstants.spacingM)
        .padding(.vertical, ThemeConstants.spacingXS)
        .background(Color.danger.opacity(0.08))
    }

    // MARK: - Response

    private var responseSection: some View {
        VStack(spacing: 0) {
            Divider()
                .padding(.horizontal, ThemeConstants.spacingM)

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        AssistantMessageBubble(
                            text: state.streamedResponse,
                            isStreaming: state.isExecuting
                        )

                        Color.clear
                            .frame(height: 1)
                            .id("responseBottom")
                    }
                    .padding(.vertical, ThemeConstants.spacingS)
                }
                .frame(maxHeight: 300)
                .onChange(of: state.streamedResponse) { _, _ in
                    withAnimation(.smooth(duration: 0.15)) {
                        proxy.scrollTo("responseBottom", anchor: .bottom)
                    }
                }
            }
        }
    }

    // MARK: - Action Bar (pill buttons)

    private var actionBar: some View {
        VStack(spacing: 0) {
            Divider()
                .padding(.horizontal, ThemeConstants.spacingM)

            HStack(spacing: ThemeConstants.spacingS + 2) {
                // Copy pill
                actionPill(
                    label: "Copy",
                    icon: "doc.on.doc",
                    foreground: Color.primaryBlue,
                    background: Color.primaryBlue.opacity(0.12)
                ) {
                    UIPasteboard.general.string = state.streamedResponse
                    let notification = UINotificationFeedbackGenerator()
                    notification.notificationOccurred(.success)
                }

                // New Search pill
                actionPill(
                    label: "New Search",
                    icon: "arrow.counterclockwise",
                    foreground: Color.textSecondary,
                    background: Color.cardBackground.opacity(0.8)
                ) {
                    state.clearResult()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                        isTextFieldFocused = true
                    }
                }

                Spacer()

                // Done pill (primary)
                Button {
                    isTextFieldFocused = false
                    state.collapse()
                } label: {
                    Text("Done")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, ThemeConstants.spacingL)
                        .padding(.vertical, ThemeConstants.spacingS)
                        .background(Color.primaryBlue)
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, ThemeConstants.spacingM)
            .padding(.vertical, ThemeConstants.spacingS)
        }
    }

    private func actionPill(
        label: String,
        icon: String,
        foreground: Color,
        background: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: ThemeConstants.spacingXS) {
                Image(systemName: icon)
                    .font(.caption.weight(.medium))
                Text(label)
                    .font(.footnote.weight(.medium))
            }
            .foregroundStyle(foreground)
            .padding(.horizontal, ThemeConstants.spacingM)
            .padding(.vertical, 7)
            .background(background)
            .clipShape(Capsule())
            .overlay(
                Capsule()
                    .stroke(Color.glassStroke.opacity(0.3), lineWidth: 0.5)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Actions

    private func submitQuery() {
        guard state.canSubmit else { return }
        isTextFieldFocused = false
        showRecents = false
        state.submitCurrentQuery()

        // Auto-collapse to the bubble after a brief moment so the app
        // isn't blocked during execution. The bubble shows a spinning
        // ring while working and a badge when results are ready.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            if state.isExecuting {
                state.collapse()
            }
        }
    }
}

#endif
