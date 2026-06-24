//
//  FloatingSearchController.swift
//  AIAgentUI
//
//  Manages a floating UIWindow overlay for the agent bubble and search bar.
//  Creates a PassThroughWindow at a high window level that only intercepts
//  touches on the actual opaque child views (bubble, search bar, dim overlay).
//  Transparent regions pass through to the main app window below.
//

#if os(iOS)

import UIKit
import SwiftUI
import os.log

/// Manages the floating overlay UIWindow for the agent search bubble.
@MainActor
final class FloatingSearchController {
    static let shared = FloatingSearchController()

    private let logger = Logger(subsystem: "com.aiagent", category: "FloatingSearch")

    private var overlayWindow: PassThroughWindow?
    private var state: FloatingSearchState { FloatingSearchState.shared }

    private init() {}

    /// Creates and displays the overlay window in the given scene.
    /// Call this once after the main window is available (e.g. in .task or .onAppear).
    /// - Returns: `true` if the overlay window was created successfully.
    @discardableResult
    func setup(windowScene: UIWindowScene) -> Bool {
        guard overlayWindow == nil else {
            logger.info("setup: overlay window already exists, skipping")
            return true
        }

        // Verify the scene has at least one existing window before proceeding.
        guard !windowScene.windows.isEmpty else {
            logger.error("setup: windowScene has no windows — aborting")
            return false
        }

        let window = PassThroughWindow(windowScene: windowScene)
        window.windowLevel = .statusBar + 1
        window.backgroundColor = .clear
        window.isUserInteractionEnabled = true

        let overlayView = FloatingSearchOverlay(state: state)
        let hostingController = UIHostingController(rootView: overlayView)

        guard hostingController.view != nil else {
            logger.error("setup: UIHostingController view is nil — aborting")
            return false
        }

        hostingController.view.backgroundColor = .clear

        window.rootViewController = hostingController
        window.isHidden = false
        window.makeKeyAndVisible()

        // Immediately resign key so the main window stays key for text input.
        if let mainWindow = windowScene.windows.first(where: { $0 !== window }) {
            mainWindow.makeKey()
        } else {
            logger.warning("setup: no other window found to restore key status")
        }

        self.overlayWindow = window
        logger.info("setup: overlay window created successfully")
        return true
    }

    /// Retries `setup` if the overlay window is not yet available.
    /// Useful when the initial setup fails because the scene was not ready.
    func retrySetupIfNeeded() {
        guard overlayWindow == nil else { return }
        if let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene {
            logger.info("retrySetupIfNeeded: retrying setup")
            setup(windowScene: scene)
        } else {
            logger.warning("retrySetupIfNeeded: no connected UIWindowScene available")
        }
    }

    /// Show the overlay window (bubble becomes visible).
    func show() {
        state.isVisible = true
        overlayWindow?.isHidden = false
    }

    /// Hide the overlay window entirely.
    func hide() {
        state.isVisible = false
        overlayWindow?.isHidden = true
    }

    /// Programmatically expand the search bar.
    func expandSearch() {
        show()
        state.expand()
    }
}

// MARK: - PassThroughWindow

/// UIWindow subclass that uses geometric hit testing to decide which
/// touches to capture vs. pass through to the main app window.
///
/// We cannot rely on `_UIHostingView.hitTest` because its behavior
/// varies across iOS versions — on some it returns itself for ALL
/// points within its bounds, blocking the entire app. Instead, we
/// explicitly check whether the touch point falls within the bubble
/// or the search bar card's known bounds.
class PassThroughWindow: UIWindow {

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        // If super says nothing is here, nothing is here.
        guard let hitView = super.hitTest(point, with: event) else {
            return nil
        }

        let state = FloatingSearchState.shared

        // If the overlay isn't visible at all, pass everything through.
        guard state.isVisible else { return nil }

        // ── Expanded state ──
        if state.isExpanded {
            let isComposing = !state.isExecuting && !state.hasResult

            if isComposing {
                // Dim overlay is shown → capture ALL touches
                // (dim background dismisses on tap, search bar is interactive)
                return hitView
            }

            // Floating mode (executing/results, no dim overlay):
            // Only capture touches on the search bar card at the top.
            // Card: top of safe area + 16pt margin, full width - 32pt padding,
            // max height ~70% of screen.
            let safeTop = safeAreaInsets.top
            let cardTop = safeTop + 16
            let cardMaxHeight = bounds.height * 0.55
            let cardLeft: CGFloat = 16
            let cardRight = bounds.width - 16

            if point.y >= cardTop - 10 && point.y <= cardTop + cardMaxHeight
                && point.x >= cardLeft && point.x <= cardRight {
                return hitView
            }

            // Also capture the close/drag handle area (above the card)
            return nil
        }

        // ── Collapsed state: only capture touches on the bubble ──
        let bubbleCenter = state.bubblePosition
        let bubbleTapRadius: CGFloat = 40  // generous tap target (80pt diameter)
        let dx = point.x - bubbleCenter.x
        let dy = point.y - bubbleCenter.y

        if (dx * dx + dy * dy) <= (bubbleTapRadius * bubbleTapRadius) {
            return hitView
        }

        // Outside the bubble → pass through to the main app
        return nil
    }
}

#endif
