//
//  AmbientAppIcon.swift
//  AIAgentUI
//
//  Created for Personal macOS AI Agent
//  Status: Active — thin wrapper over the shared `AmbientRing` design-system
//  primitive. The previous bespoke implementation was replaced with a
//  pixel-close match to `AmbientHeader.jsx` so the macOS panel and iOS
//  surfaces share the same visual vocabulary.
//

import SwiftUI

/// Status-reactive ambient app icon used in the floating panel header.
///
/// This view keeps the existing `AmbientAppIcon(status:isConnected:)` public
/// signature for backwards compatibility with all call sites. Internally it
/// delegates to the shared `AmbientRing` primitive. The JSX bundle folds the
/// connection indicator into the activity dot on the ring itself, so the
/// `isConnected` flag now only tints the dot colour.
struct AmbientAppIcon: View {

    let status: AgentStatus
    let isConnected: Bool

    init(status: AgentStatus, isConnected: Bool) {
        self.status = status
        self.isConnected = isConnected
    }

    var body: some View {
        ZStack {
            AmbientRing(status: effectiveStatus, size: 28)
        }
        .frame(width: 32, height: 32) // 28pt ring + 4pt activity-dot bleed
    }

    /// When the app is disconnected, force the ring into an error-like state
    /// so the visual is consistent with the JSX spec's single-colour ring.
    private var effectiveStatus: AgentStatus {
        if !isConnected && !status.isError {
            return .error(message: "Disconnected")
        }
        return status
    }
}

// MARK: - Preview

#if DEBUG
struct AmbientAppIcon_Previews: PreviewProvider {
    static var previews: some View {
        VStack(spacing: 20) {
            AmbientAppIcon(status: .idle, isConnected: true)
            AmbientAppIcon(status: .thinking, isConnected: true)
            AmbientAppIcon(status: .callingTool(toolName: "search"), isConnected: true)
            AmbientAppIcon(status: .streaming, isConnected: true)
            AmbientAppIcon(status: .error(message: "fail"), isConnected: false)
        }
        .padding()
        .background(Color.panelBackground)
    }
}
#endif
