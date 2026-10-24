#if os(macOS)
//
//  LaunchAtLoginController.swift
//  AIAgentUI
//
//  "Open at login" through `SMAppService.mainApp` (moved out of `AIAgentUIApp.swift` and made
//  internal by T13 for T11 Q1, so Settings › General uses it instead of a copy). Only a
//  packaged `.app` can register a login item.
//

import Foundation
#if canImport(ServiceManagement)
import ServiceManagement
#endif

@MainActor
enum LaunchAtLoginController {
    struct RuntimeSupport {
        let isAvailable: Bool
        let message: String
    }

    static func runtimeSupport() -> RuntimeSupport {
        #if canImport(ServiceManagement)
        if Bundle.main.bundleURL.pathExtension.lowercased() != "app" {
            return RuntimeSupport(
                isAvailable: false,
                message: "Unavailable in development runtime. Use the packaged app build to enable Launch at login."
            )
        }
        return RuntimeSupport(isAvailable: true, message: "Available in this runtime.")
        #else
        return RuntimeSupport(isAvailable: false, message: "Requires macOS 13+ ServiceManagement support.")
        #endif
    }

    static func currentState(defaultValue: Bool) -> Bool {
        guard runtimeSupport().isAvailable else { return defaultValue }
        #if canImport(ServiceManagement)
        switch SMAppService.mainApp.status {
        case .enabled:
            return true
        case .notRegistered, .notFound, .requiresApproval:
            return false
        @unknown default:
            return false
        }
        #else
        return defaultValue
        #endif
    }

    static func setEnabled(_ enabled: Bool) throws {
        let support = runtimeSupport()
        guard support.isAvailable else {
            throw NSError(domain: "AIAgentUI.Settings", code: -1,
                          userInfo: [NSLocalizedDescriptionKey: support.message])
        }
        #if canImport(ServiceManagement)
        let service = SMAppService.mainApp
        if enabled {
            if service.status != .enabled { try service.register() }
        } else if service.status == .enabled {
            try service.unregister()
        }
        #endif
    }
}
#endif
