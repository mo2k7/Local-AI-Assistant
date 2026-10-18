#if os(macOS)
import AppKit
import ApplicationServices
import Foundation

/// Turns on the full accessibility tree in apps that only build it on request,
/// and decides whether an app exposes a usable tree at all (the perception tier).
///
/// - Chromium browsers build web-content AX only when asked: set
///   `AXManualAccessibility` and `AXEnhancedUserInterface` on the app element.
/// - Electron apps honour `AXManualAccessibility` (precision varies by app).
///   `AXEnhancedUserInterface` is not set there: it is only needed by Chromium
///   and is known to disturb window animations in other apps.
enum AXEnablement {
    enum AppKind: Equatable, Sendable {
        case chromium, electron, native
    }

    static let chromiumBundleIDs: Set<String> = [
        "com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.dev",
        "com.google.Chrome.canary", "org.chromium.Chromium", "com.brave.Browser",
        "com.brave.Browser.beta", "com.microsoft.edgemac", "com.microsoft.edgemac.Beta",
        "com.vivaldi.Vivaldi", "company.thebrowser.Browser", "com.operasoftware.Opera",
    ]

    static func kind(bundleID: String?, bundleURL: URL?) -> AppKind {
        if let bundleID, chromiumBundleIDs.contains(bundleID) { return .chromium }
        if let bundleURL {
            let electron = bundleURL.appendingPathComponent("Contents/Frameworks/Electron Framework.framework")
            if FileManager.default.fileExists(atPath: electron.path) { return .electron }
        }
        return .native
    }

    static func attributes(for kind: AppKind) -> [String] {
        switch kind {
        case .chromium: return ["AXManualAccessibility", "AXEnhancedUserInterface"]
        case .electron: return ["AXManualAccessibility"]
        case .native: return []
        }
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var prepared: Set<pid_t> = []

    static func isPrepared(_ pid: pid_t) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return prepared.contains(pid)
    }

    /// Enables the tree for `pid` when it is a Chromium or Electron app.
    /// Idempotent: each process is prepared once. Returns true only on the call
    /// that newly enabled it (the app may need a moment to build the tree, so
    /// that perceive sends no image, Ruling 54).
    @discardableResult
    static func prepare(pid: pid_t, deadline: Date? = nil) -> Bool {
        guard !isPrepared(pid) else { return false }
        let running = NSRunningApplication(processIdentifier: pid)
        let attrs = attributes(for: kind(bundleID: running?.bundleIdentifier, bundleURL: running?.bundleURL))
        guard !attrs.isEmpty else { return false }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        return prepare(pid: pid, attributes: attrs, deadline: deadline) { name in
            AXUIElementSetAttributeValue(app, name as CFString, kCFBooleanTrue) == .success
        }
    }

    /// The pid is marked prepared only when EVERY attribute set was attempted
    /// (a deadline that cut the loop short leaves it unprepared, to retry) and
    /// at least one succeeded.
    static func prepare(pid: pid_t, attributes: [String], deadline: Date?, set: (String) -> Bool) -> Bool {
        guard !isPrepared(pid) else { return false }
        var any = false
        for name in attributes {
            if let deadline, Date() >= deadline { return false }
            if set(name) { any = true }
        }
        guard any else { return false }
        lock.lock(); defer { lock.unlock() }
        return prepared.insert(pid).inserted
    }

    // MARK: Tier

    /// Roles that show the tree carries readable text.
    static let textRoles: Set<String> = [
        "AXStaticText", "AXTextField", "AXTextArea", "AXComboBox", "AXHeading", "AXLink",
    ]

    /// `"canvas"` when the focused element is a web area or group with no text
    /// below it (Google Docs, Office web draw onto a canvas), else `"ax"`.
    static func tier(focusedRole: String?, descendantRoles: [String]) -> String {
        guard let focusedRole, focusedRole == "AXWebArea" || focusedRole == "AXGroup" else { return "ax" }
        return descendantRoles.contains(where: textRoles.contains) ? "ax" : "canvas"
    }

    /// Reads the focused element's role and a bounded depth-first sample of the
    /// roles below it (depth-first reaches text in deeply nested pages quickly).
    /// Stops at `deadline`; running out of time gives no verdict, so `"ax"`.
    static func tier(
        focused: AXUIElement?, reader: any AXAttributeReading, deadline: Date, sampleLimit: Int = 150
    ) -> String {
        guard let focused, Date() < deadline else { return "ax" }
        let attrs = AXElementMapBuilder.values(reader.read(focused, [kAXRoleAttribute, kAXChildrenAttribute]))
        let role = attrs[kAXRoleAttribute] as? String
        guard role == "AXWebArea" || role == "AXGroup" else { return "ax" }
        var roles: [String] = []
        var stack = Array(AXElementMapBuilder.asElements(attrs[kAXChildrenAttribute]).reversed())
        while let child = stack.popLast(), roles.count < sampleLimit {
            guard Date() < deadline else { return "ax" }
            let v = AXElementMapBuilder.values(reader.read(child, [kAXRoleAttribute, kAXChildrenAttribute]))
            guard let r = v[kAXRoleAttribute] as? String else { continue }
            roles.append(r)
            if textRoles.contains(r) { break }
            stack.append(contentsOf: AXElementMapBuilder.asElements(v[kAXChildrenAttribute]).reversed())
        }
        return tier(focusedRole: role, descendantRoles: roles)
    }
}
#endif
