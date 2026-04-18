//
//  FloatingSearchOverlay.swift
//  AIAgentUI
//
//  Root SwiftUI view hosted in the overlay window.
//  Switches between FloatingAgentBubble (collapsed) and FloatingSearchBar
//  (expanded) based on the shared FloatingSearchState. The dim background
//  captures taps to dismiss. The bubble fully disappears (opacity 0) when
//  the search bar is shown, and the search bar slides down from the top
//  with a spring animation.
//

#if os(iOS)

import SwiftUI

/// Root overlay view for the floating agent search.
/// Hosted inside a PassThroughWindow so transparent regions
/// forward touches to the main app window underneath.
///
/// UX modes:
/// - **Composing** (expanded + not executing): Dim background blocks app, full search bar.
/// - **Executing / Results** (expanded + executing/hasResult): NO dim background.
///   The search card floats at the top; the app remains fully interactive underneath.
/// - **Collapsed**: Only the bubble is visible.
struct FloatingSearchOverlay: View {
    @ObservedObject var state: FloatingSearchState

    /// True when the user is actively typing (before hitting send).
    /// The dim overlay only appears in this phase.
    private var isComposing: Bool {
        state.isExpanded && !state.isExecuting && !state.hasResult
    }

    var body: some View {
        ZStack {
            if state.isExpanded {
                // Dim background — ONLY while composing a new query.
                // During execution / results, the app stays interactive.
                if isComposing {
                    Color.black.opacity(0.4)
                        .ignoresSafeArea()
                        .onTapGesture {
                            UIApplication.shared.sendAction(
                                #selector(UIResponder.resignFirstResponder),
                                to: nil, from: nil, for: nil
                            )
                            state.collapse()
                        }
                        .modifier(BlurReplaceTransitionModifier())
                }

                // Search bar slides down from top
                FloatingSearchBar(state: state)
                    .transition(.asymmetric(
                        insertion: .move(edge: .top)
                            .combined(with: .opacity),
                        removal: .move(edge: .top)
                            .combined(with: .opacity)
                    ))
            }

            // Floating bubble -- fully hidden when expanded
            if state.isVisible {
                FloatingAgentBubble(state: state)
                    .position(state.bubblePosition)
                    .opacity(state.isExpanded ? 0 : 1)
                    .scaleEffect(state.isExpanded ? 0.5 : 1.0)
                    .allowsHitTesting(!state.isExpanded)
                    .animation(.spring(response: 0.3, dampingFraction: 0.85), value: state.isExpanded)
            }
        }
        .animation(.spring(response: 0.28, dampingFraction: 0.88), value: state.isExpanded)
    }
}

// MARK: - Transition Modifier

/// Applies `.transition(.blurReplace)` for a polished blur dissolve effect.
private struct BlurReplaceTransitionModifier: ViewModifier {
    func body(content: Content) -> some View {
        content.transition(.blurReplace)
    }
}

#endif
