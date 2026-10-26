//
//  StartupModal.swift
//  AIAgentUI
//
//  Created for Personal macOS AI Agent
//  Status: Active - Modern startup/initialization modal
//

import SwiftUI

/// Startup phase for UI display
enum StartupPhase: Equatable {
    case initializing
    case startingBackend
    case connectingToBackend
    case performingHealthCheck
    case loadingDiagnostics
    case loadingModels
    case loadingSessions
    case ready
    case failed(String)
    
    var title: String {
        switch self {
        case .initializing:
            return "Initializing"
        case .startingBackend:
            return "Starting AI Engine"
        case .connectingToBackend:
            return "Connecting"
        case .performingHealthCheck:
            return "Verifying"
        case .loadingDiagnostics:
            return "System Check"
        case .loadingModels:
            return "AI Models"
        case .loadingSessions:
            return "Restoring Sync"
        case .ready:
            return "Ready"
        case .failed:
            return "Error"
        }
    }
    
    var subtitle: String {
        switch self {
        case .initializing:
            return "Preparing components..."
        case .startingBackend:
            return "Launching Python backend..."
        case .connectingToBackend:
            return "Establishing connection..."
        case .performingHealthCheck:
            return "Running health checks..."
        case .loadingDiagnostics:
            return "Validating end-to-end setup..."
        case .loadingModels:
            return "Fetching available AI models..."
        case .loadingSessions:
            return "Synchronizing local data..."
        case .ready:
            return "AI Agent is ready!"
        case .failed(let message):
            return message
        }
    }
    
    var symbolName: String {
        switch self {
        case .initializing:
            return "gearshape.2"
        case .startingBackend:
            return "brain"
        case .connectingToBackend:
            return "network"
        case .performingHealthCheck:
            return "stethoscope"
        case .loadingDiagnostics:
            return "cpu"
        case .loadingModels:
            return "sparkles"
        case .loadingSessions:
            return "arrow.triangle.2.circlepath"
        case .ready:
            return "checkmark.circle"
        case .failed:
            return "exclamationmark.triangle"
        }
    }
    
    var color: Color {
        switch self {
        case .initializing, .startingBackend, .connectingToBackend, .performingHealthCheck,
             .loadingDiagnostics, .loadingModels, .loadingSessions:
            return .primaryBlue
        case .ready:
            return .success
        case .failed:
            return .danger
        }
    }
    
    var isLoading: Bool {
        switch self {
        case .initializing, .startingBackend, .connectingToBackend, .performingHealthCheck,
             .loadingDiagnostics, .loadingModels, .loadingSessions:
            return true
        case .ready, .failed:
            return false
        }
    }
}

/// Modern startup modal with Liquid Glass styling
struct StartupModal: View {
    let phase: StartupPhase
    var onRetry: (() -> Void)?
    var onQuit: (() -> Void)?
    var onOpenSettings: (() -> Void)?
    
    @State private var opacity: Double = 1.0
    
    var body: some View {
        ZStack {
            // Blurred background
            Color.black.opacity(0.3)
                .ignoresSafeArea()

            // Modal card
            VStack(spacing: ThemeConstants.spacingXL) {
                // Animated icon
                iconView

                // Status text
                VStack(spacing: ThemeConstants.spacingS) {
                    Text(phase.title)
                        .font(.title3.weight(.semibold))
                        .foregroundColor(.textPrimary)

                    Text(phase.subtitle)
                        .font(.subheadline)
                        .foregroundColor(.textSecondary)
                        .multilineTextAlignment(.center)
                        .lineLimit(3)
                }

                // Progress indicator (for loading states)
                if phase.isLoading {
                    ProgressView()
                        .progressViewStyle(CircularProgressViewStyle(tint: .primaryBlue))
                        .scaleEffect(0.8)
                }

                // Error actions
                if case .failed(let message) = phase {
                    VStack(spacing: ThemeConstants.spacingM) {
                        HStack(spacing: ThemeConstants.spacingM) {
                            Button(action: { onRetry?() }) {
                                Label("Retry", systemImage: "arrow.clockwise")
                                    .font(.footnote.weight(.medium))
                                    .foregroundColor(.white)
                                    .padding(.horizontal, ThemeConstants.spacingL)
                                    .padding(.vertical, ThemeConstants.spacingS)
                                    .background(Color.primaryBlue)
                                    .clipShape(RoundedRectangle(cornerRadius: ThemeConstants.cornerRadiusSmall))
                            }
                            .buttonStyle(.plain)

                            Button(action: { onQuit?() }) {
                                Text("Quit")
                                    .font(.footnote.weight(.medium))
                                    .foregroundColor(.textSecondary)
                                    .padding(.horizontal, ThemeConstants.spacingL)
                                    .padding(.vertical, ThemeConstants.spacingS)
                                    .background(Color.textSecondary.opacity(0.2))
                                    .clipShape(RoundedRectangle(cornerRadius: ThemeConstants.cornerRadiusSmall))
                            }
                            .buttonStyle(.plain)
                        }

                        // Show Settings button when API key is needed
                        if message.lowercased().contains("api key") || onOpenSettings != nil {
                            Button(action: { onOpenSettings?() }) {
                                Label("Open Settings", systemImage: "gearshape")
                                    .font(.footnote.weight(.medium))
                                    .foregroundColor(.primaryBlue)
                                    .padding(.horizontal, ThemeConstants.spacingL)
                                    .padding(.vertical, ThemeConstants.spacingS)
                                    .background(Color.primaryBlue.opacity(0.15))
                                    .clipShape(RoundedRectangle(cornerRadius: ThemeConstants.cornerRadiusSmall))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(ThemeConstants.spacingXL + 8)
            .frame(width: 280)
            .background(
                RoundedRectangle(cornerRadius: ThemeConstants.cornerRadiusLarge)
                    .fill(.ultraThinMaterial)
                    .shadow(color: .black.opacity(0.2), radius: 20, x: 0, y: 10)
            )
            .overlay(
                RoundedRectangle(cornerRadius: ThemeConstants.cornerRadiusLarge)
                    .stroke(Color.glassHighlight, lineWidth: 1)
            )
        }
        .animation(AnimationConstants.standard, value: phase)
    }
    
    @ViewBuilder
    private var iconView: some View {
        ZStack {
            // Glow effect
            Circle()
                .fill(phase.color.opacity(0.2))
                .frame(width: 80, height: 80)
                .blur(radius: 10)
            
            // Icon circle
            Circle()
                .fill(
                    LinearGradient(
                        gradient: Gradient(colors: [
                            phase.color.opacity(0.8),
                            phase.color
                        ]),
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .frame(width: 60, height: 60)
                .shadow(color: phase.color.opacity(0.5), radius: 10, x: 0, y: 5)
            
            // Icon
            Image(systemName: phase.symbolName)
                .font(.title2.weight(.medium))
                .foregroundColor(.white)
                .modifier(StartupIconMotion(isLoading: phase.isLoading))
        }
    }

}

/// Repeating transactions belong only to the icon transforms, never the modal or window.
struct StartupIconMotion: ViewModifier {
    let isLoading: Bool
    @ReducedMotion private var reduceMotion
    @State private var rotation: Double = 0
    @State private var scale: CGFloat = 1

    func body(content: Content) -> some View {
        content
            .rotationEffect(.degrees(rotation))
            .animation(isLoading && !reduceMotion
                ? .linear(duration: 2).repeatForever(autoreverses: false) : nil,
                value: rotation)
            .scaleEffect(scale)
            .animation(isLoading && !reduceMotion
                ? AnimationConstants.gentle.repeatForever(autoreverses: true) : nil,
                value: scale)
            .onAppear { updateMotion() }
            .onChange(of: isLoading) { _, _ in updateMotion() }
            .onChange(of: reduceMotion) { _, _ in updateMotion() }
    }

    private func updateMotion() {
        rotation = isLoading && !reduceMotion ? 360 : 0
        scale = isLoading && !reduceMotion ? 1.1 : 1
    }
}

/// Startup overlay that can be shown over the main content
struct StartupOverlay: View {
    @ObservedObject var appState: AppState
    @ObservedObject var connectionState: ConnectionState = .shared
    var onOpenSettings: (() -> Void)?

    var body: some View {
        Group {
            switch connectionState.startupPhase {
            case .ready:
                EmptyView()
            default:
                StartupModal(
                    phase: connectionState.startupPhase,
                    onRetry: {
                        Task {
                            await appState.retryStartup()
                        }
                    },
                    onQuit: {
                        #if os(iOS)
                        // On iOS, "Quit" dismisses the error and lets user access the app
                        connectionState.startupPhase = .ready
                        #else
                        PlatformAppActions.terminate()
                        #endif
                    },
                    onOpenSettings: onOpenSettings
                )
                .transition(.opacity.combined(with: .scale(scale: 0.95)))
            }
        }
        .animation(AnimationConstants.standard, value: connectionState.startupPhase)
    }
}

// MARK: - Previews

#if DEBUG
struct StartupModal_Previews: PreviewProvider {
    static var previews: some View {
        Group {
            StartupModal(phase: .initializing)
                .previewDisplayName("Initializing")
            
            StartupModal(phase: .startingBackend)
                .previewDisplayName("Starting Backend")
            
            StartupModal(phase: .connectingToBackend)
                .previewDisplayName("Connecting")
            
            StartupModal(phase: .ready)
                .previewDisplayName("Ready")
            
            StartupModal(
                phase: .failed("Could not find Python environment"),
                onRetry: {},
                onQuit: {}
            )
            .previewDisplayName("Failed")
        }
        .frame(width: 400, height: 400)
        .background(Color.gray)
    }
}
#endif
