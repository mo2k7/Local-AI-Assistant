//
//  DocumentViewerModal.swift
//  AIAgentUI
//
//  Created for Personal macOS AI Agent
//  Status: Active - Full screen immersive viewer with contextual chat
//

import SwiftUI

extension Notification.Name {
    static let documentSearchRequested = Notification.Name("documentSearchRequested")
}

/// Main modal for viewing a document and engaging in a scoped, persistent chat about it.
struct DocumentViewerModal: View {
    let url: URL
    let onDismiss: () -> Void
    
    @ObservedObject var appState: AppState = .shared
    
    @State private var searchQuery: String = ""
    @State private var searchDebounceTask: Task<Void, Never>?
    @State private var isSearchExpanded: Bool = false
    @FocusState private var isSearchFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            // Header: sits below safe area on iOS
            modalHeader
            
            // Content: fills remaining space
            ZStack(alignment: .bottom) {
                EnhancedDocumentPreviewer(url: url)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                
                // Chat overlay anchored to bottom
                DocumentChatOverlay(appState: appState, documentURL: url)
            }
        }
        #if os(iOS)
        .edgesIgnoringSafeArea(.bottom) // Let content extend to bottom, but respect top safe area
        #endif
    }
    
    private var modalHeader: some View {
        HStack(spacing: ThemeConstants.spacingS) {
            // Document Icon
            Image(systemName: url.isFileURL ? "doc.fill" : "globe")
                .font(.headline)
                .foregroundColor(.primaryBlue)

            // Flexible title
            Text(url.lastPathComponent)
                .font(.headline)
                .foregroundColor(.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer()

            // Search Bar
            #if os(macOS)
            // Only the remote `WebViewPreview` registers an observer for
            // `.documentSearchRequested`. Local files use `QuickLookPreview`,
            // which has no observer, so the search box would be a dead
            // control there — hide it for `file://` URLs (H-6).
            if !url.isFileURL {
                searchBar
                    .frame(width: 220)
                    .padding(.trailing, ThemeConstants.spacingXS)
            }
            #else
            // iOS: compact search toggle
            if isSearchExpanded {
                searchBar
                    .frame(maxWidth: 200)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            } else {
                Button(action: {
                    withAnimation(.smooth(duration: 0.25)) {
                        isSearchExpanded = true
                    }
                }) {
                    Image(systemName: "magnifyingglass")
                        .font(.subheadline.weight(.medium))
                        .foregroundColor(.textSecondary)
                        .frame(width: 32, height: 32)
                        .background(
                            Circle().fill(.thinMaterial)
                        )
                        .overlay(
                            Circle().stroke(Color.glassStroke.opacity(0.5), lineWidth: 0.5)
                        )
                }
                .buttonStyle(.plain)
            }
            #endif

            // Close Button
            Button(action: onDismiss) {
                Text("Done")
                    .font(.subheadline.weight(.semibold))
            }
            .buttonStyle(.borderedProminent)
            .tint(.primaryBlue)
            .cornerRadius(ThemeConstants.cornerRadiusSmall)
        }
        .padding(.horizontal, ThemeConstants.spacingM)
        .padding(.vertical, ThemeConstants.spacingS)
        .background(.regularMaterial)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Color.glassStroke.opacity(0.5))
                .frame(height: 0.5)
        }
        .shadow(color: Color.black.opacity(0.12), radius: 8, x: 0, y: 4)
    }

    private var searchBar: some View {
        HStack(spacing: ThemeConstants.spacingXS + 2) {
            Image(systemName: "magnifyingglass")
                .font(.caption.weight(.semibold))
                .foregroundColor(isSearchFocused ? .primaryBlue : .textSecondary)

            TextField("Search preview...", text: $searchQuery)
                .textFieldStyle(.plain)
                .font(.subheadline)
                .foregroundColor(.textPrimary)
                .focused($isSearchFocused)
                .onSubmit {
                    performSearch(searchQuery)
                }
                .onChange(of: searchQuery) { _, newValue in
                    searchDebounceTask?.cancel()
                    searchDebounceTask = Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 300_000_000)
                        guard !Task.isCancelled else { return }
                        performSearch(newValue)
                    }
                }

            if !searchQuery.isEmpty {
                Button(action: {
                    searchQuery = ""
                    performSearch("")
                }) {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundColor(.textTertiary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, ThemeConstants.spacingS)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: ThemeConstants.cornerRadiusMedium, style: .continuous)
                .fill(.thinMaterial)
        )
        .overlay(
            RoundedRectangle(cornerRadius: ThemeConstants.cornerRadiusMedium, style: .continuous)
                .stroke(
                    isSearchFocused ? Color.primaryBlue.opacity(0.52) : Color.glassStroke.opacity(0.5),
                    lineWidth: isSearchFocused ? 2 : 0.5
                )
        )
        .animation(.smooth(duration: 0.15), value: isSearchFocused)
    }
    
    private func performSearch(_ query: String) {
        NotificationCenter.default.post(
            name: .documentSearchRequested,
            object: nil,
            userInfo: ["query": query]
        )
    }
}

#if DEBUG
struct DocumentViewerModal_Previews: PreviewProvider {
    static var previews: some View {
        DocumentViewerModal(url: URL(string: "https://apple.com")!) {}
    }
}
#endif
