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

    /// Which pids have their tree enabled, and since when (W2). Entries are
    /// keyed on (pid, launch date) so a reused pid never inherits another
    /// process's enable (Ruling 75); they are dropped when the app terminates.
    final class State: @unchecked Sendable {
        static let shared: State = {
            let state = State()
            state.observeTerminations()
            return state
        }()

        private let lock = NSLock()
        private var enabled: [pid_t: (launch: Date?, at: Date)] = [:]
        private let launchDate: @Sendable (pid_t) -> Date?
        private var observer: NSObjectProtocol?

        init(launchDate: @escaping @Sendable (pid_t) -> Date? = { NSRunningApplication(processIdentifier: $0)?.launchDate }) {
            self.launchDate = launchDate
        }

        /// When `pid`'s tree was enabled, if it was enabled for THIS process.
        func enabledSince(_ pid: pid_t) -> Date? {
            let current = launchDate(pid)
            lock.lock(); defer { lock.unlock() }
            guard let entry = enabled[pid] else { return nil }
            guard entry.launch == current else {
                enabled.removeValue(forKey: pid)        // stale: another process now has this pid
                return nil
            }
            return entry.at
        }

        /// Records the enable; false if it was already recorded for this process.
        func markEnabled(_ pid: pid_t, at date: Date) -> Bool {
            guard enabledSince(pid) == nil else { return false }
            let launch = launchDate(pid)
            lock.lock(); defer { lock.unlock() }
            enabled[pid] = (launch, date)
            return true
        }

        func forget(_ pid: pid_t) {
            lock.lock(); defer { lock.unlock() }
            enabled.removeValue(forKey: pid)
        }

        private func observeTerminations() {
            observer = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: nil
            ) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                if let pid = app?.processIdentifier { self?.forget(pid) }
            }
        }
    }

    /// The tree-building app gets this long before its image may be sent (W2).
    static let settleSeconds: TimeInterval = 2.0
    /// `enableTree`'s own deadline (W3).
    static let enableBudget: TimeInterval = 0.3

    static func isPrepared(_ pid: pid_t, state: State = .shared) -> Bool {
        state.enabledSince(pid) != nil
    }

    /// Enables the tree for `pid` when it is a Chromium or Electron app.
    /// Idempotent: each process is prepared once. Returns true only on the call
    /// that newly enabled it.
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

    /// The pid is marked prepared (with the time) only when EVERY attribute
    /// set was attempted (a deadline that cut the loop short leaves it
    /// unprepared, to retry) and at least one succeeded.
    static func prepare(pid: pid_t, attributes: [String], deadline: Date?, state: State = .shared,
                        now: Date = Date(), set: (String) -> Bool) -> Bool {
        guard !isPrepared(pid, state: state) else { return false }
        var any = false
        for name in attributes {
            if let deadline, Date() >= deadline { return false }
            if set(name) { any = true }
        }
        guard any else { return false }
        return state.markEnabled(pid, at: now)
    }

    /// May this perceive send an image for `pid`? Native apps: yes. Chromium /
    /// Electron: only once the tree was enabled AND has had `settleSeconds` to
    /// build (an enable that failed, or never ran, means no image).
    static func isTreeReady(pid: pid_t, kind: AppKind, state: State = .shared, now: Date = Date()) -> Bool {
        guard kind != .native else { return true }
        guard let since = state.enabledSince(pid) else { return false }
        return now.timeIntervalSince(since) >= settleSeconds
    }

    static func isTreeReady(pid: pid_t) -> Bool {
        let running = NSRunningApplication(processIdentifier: pid)
        return isTreeReady(pid: pid, kind: kind(bundleID: running?.bundleIdentifier, bundleURL: running?.bundleURL))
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
