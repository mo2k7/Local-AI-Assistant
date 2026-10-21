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
        /// Chromium browsers and apps embedding the Chromium Embedded Framework.
        case chromium
        case electron
        /// Firefox builds its web-content tree when AXEnhancedUserInterface is set.
        case firefox
        case native
    }

    static let chromiumBundleIDs: Set<String> = [
        "com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.dev",
        "com.google.Chrome.canary", "org.chromium.Chromium", "com.brave.Browser",
        "com.brave.Browser.beta", "com.brave.Browser.nightly", "com.microsoft.edgemac",
        "com.microsoft.edgemac.Beta", "com.microsoft.edgemac.Dev", "com.microsoft.edgemac.Canary",
        "com.vivaldi.Vivaldi", "company.thebrowser.Browser", "com.operasoftware.Opera",
        "com.operasoftware.OperaGX",
    ]

    static let firefoxBundleIDs: Set<String> = [
        "org.mozilla.firefox", "org.mozilla.firefoxdeveloperedition", "org.mozilla.nightly",
    ]

    /// PWA shims ("installed web apps") are Chromium windows (N3).
    static let chromiumShimPrefixes = [
        "com.google.Chrome.app.", "com.google.Chrome.beta.app.", "com.google.Chrome.dev.app.",
        "com.google.Chrome.canary.app.", "com.microsoft.edgemac.app.", "com.brave.Browser.app.",
        "com.vivaldi.Vivaldi.app.", "org.chromium.Chromium.app.",
    ]

    /// A framework under `Contents/Frameworks` whose name contains one of these
    /// marks a Chromium derivative (N3), whatever its bundle id.
    static let chromiumFrameworkMarks = ["Chromium", "Chrome", "Electron", "Edge", "Brave", "Opera", "Vivaldi",
                                         "Yandex", "Whale"]

    /// Lazy-AX apps (L4/N3) are never `.native`: they get the enable and the
    /// settle. Known ids first, then the bundle's contents (Gecko derivatives
    /// ship XUL; Chromium derivatives ship a Chromium-family framework).
    static func kind(bundleID: String?, bundleURL: URL?) -> AppKind {
        if let bundleID {
            if chromiumBundleIDs.contains(bundleID) { return .chromium }
            if firefoxBundleIDs.contains(bundleID) { return .firefox }
            if chromiumShimPrefixes.contains(where: bundleID.hasPrefix) { return .chromium }
        }
        if let bundleURL {
            let frameworks = bundleURL.appendingPathComponent("Contents/Frameworks")
            let fm = FileManager.default
            if fm.fileExists(atPath: frameworks.appendingPathComponent("Electron Framework.framework").path) {
                return .electron
            }
            let names = (try? fm.contentsOfDirectory(atPath: frameworks.path)) ?? []
            if names.contains(where: { name in chromiumFrameworkMarks.contains(where: name.contains) }) {
                return .chromium            // includes "Chromium Embedded Framework"
            }
            if hasChromiumStructure(frameworks: frameworks, entries: names) { return .chromium }
            let macOS = bundleURL.appendingPathComponent("Contents/MacOS")
            if fm.fileExists(atPath: macOS.appendingPathComponent("XUL").path)
                || fm.fileExists(atPath: macOS.appendingPathComponent("XUL.framework").path)
                || fm.fileExists(atPath: frameworks.appendingPathComponent("XUL.framework").path) {
                return .firefox
            }
        }
        return .native
    }

    /// Ruling 103: Chromium by STRUCTURE, whatever the framework is called
    /// (ChatGPT ships "Codex Framework.framework"):
    /// - a `* (Renderer).app` (incl. `* Helper (Renderer).app`) in a
    ///   framework's `Helpers/`, or directly in `Contents/Frameworks/`;
    /// - `Libraries/libvk_swiftshader.dylib` in a framework.
    /// Both the framework root and `Versions/Current` are checked.
    static func hasChromiumStructure(frameworks: URL, entries: [String]) -> Bool {
        let fm = FileManager.default
        func isRenderer(_ name: String) -> Bool { name.hasSuffix(" (Renderer).app") }
        if entries.contains(where: isRenderer) { return true }
        for fw in entries where fw.hasSuffix(".framework") {
            let root = frameworks.appendingPathComponent(fw)
            for base in [root, root.appendingPathComponent("Versions/Current")] {
                let helpers = (try? fm.contentsOfDirectory(atPath: base.appendingPathComponent("Helpers").path)) ?? []
                if helpers.contains(where: isRenderer) { return true }
                if fm.fileExists(atPath: base.appendingPathComponent("Libraries/libvk_swiftshader.dylib").path) {
                    return true
                }
            }
        }
        return false
    }

    /// `pid`'s kind, cached per process (Ruling 103 perf): bundle contents are
    /// read once per (pid, launch date), and the entry goes with the app.
    static func kind(pid: pid_t, state: State = .shared) -> AppKind {
        let running = NSRunningApplication(processIdentifier: pid)
        // No bundle URL: the contents checks could not run, so never cache.
        return state.kind(for: pid, cacheable: running?.bundleURL != nil) {
            kind(bundleID: running?.bundleIdentifier, bundleURL: running?.bundleURL)
        }
    }

    static func attributes(for kind: AppKind) -> [String] {
        switch kind {
        case .chromium: return ["AXManualAccessibility", "AXEnhancedUserInterface"]
        case .electron: return ["AXManualAccessibility"]
        case .firefox: return ["AXEnhancedUserInterface"]
        case .native: return []
        }
    }

    /// The settle clock: monotonic seconds since boot (wall-clock changes
    /// can't shorten or skip the settle).
    static func uptime() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

    /// Which pids have their tree enabled, and since when (W2). Entries are
    /// keyed on (pid, launch date) so a reused pid never inherits another
    /// process's enable (Ruling 75); they are dropped when the app terminates.
    final class State: @unchecked Sendable {
        static let shared: State = {
            let state = State()
            state.observeTerminations(on: NSWorkspace.shared.notificationCenter)
            return state
        }()

        private let lock = NSLock()
        private var enabled: [pid_t: (launch: Date?, at: TimeInterval)] = [:]
        private var kinds: [pid_t: (launch: Date?, kind: AppKind)] = [:]
        private let launchDate: @Sendable (pid_t) -> Date?
        private var observer: NSObjectProtocol?

        init(launchDate: @escaping @Sendable (pid_t) -> Date? = { NSRunningApplication(processIdentifier: $0)?.launchDate }) {
            self.launchDate = launchDate
        }

        /// When `pid`'s tree was enabled (uptime seconds), if it was enabled
        /// for THIS process. A process without a launch date can't be told
        /// apart from a later one on the same pid: never "enabled".
        func enabledSince(_ pid: pid_t) -> TimeInterval? {
            guard let current = launchDate(pid) else { return nil }
            lock.lock(); defer { lock.unlock() }
            guard let entry = enabled[pid] else { return nil }
            guard entry.launch == current else {
                enabled.removeValue(forKey: pid)        // stale: another process now has this pid
                return nil
            }
            return entry.at
        }

        /// Records the enable; false if it was already recorded for this process.
        func markEnabled(_ pid: pid_t, at date: TimeInterval) -> Bool {
            guard enabledSince(pid) == nil, let launch = launchDate(pid) else { return false }   // nil: never recorded
            lock.lock(); defer { lock.unlock() }
            enabled[pid] = (launch, date)
            return true
        }

        func forget(_ pid: pid_t) {
            lock.lock(); defer { lock.unlock() }
            enabled.removeValue(forKey: pid)
            kinds.removeValue(forKey: pid)
        }

        /// The cached kind for THIS process on `pid`, else `compute()` (stored).
        /// Nothing is cached without a launch date (nil == nil is not the same
        /// process) or when the caller says the input was incomplete.
        func kind(for pid: pid_t, cacheable: Bool = true, compute: () -> AppKind) -> AppKind {
            guard cacheable, let launch = launchDate(pid) else { return compute() }
            lock.lock()
            if let entry = kinds[pid], entry.launch == launch { lock.unlock(); return entry.kind }
            lock.unlock()
            let computed = compute()
            lock.lock(); kinds[pid] = (launch, computed); lock.unlock()
            return computed
        }

        /// Forgets a pid when its app terminates (the token is kept for the
        /// state's lifetime).
        func observeTerminations(on center: NotificationCenter) {
            observer = center.addObserver(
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

    /// Enables the tree for `pid` when it is a Chromium, CEF, Electron or Firefox app.
    /// Idempotent: each process is prepared once. Returns true only on the call
    /// that newly enabled it.
    @discardableResult
    static func prepare(pid: pid_t, deadline: Date? = nil) -> Bool {
        guard !isPrepared(pid) else { return false }
        let attrs = attributes(for: kind(pid: pid))
        guard !attrs.isEmpty else { return false }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        // The caller's wall-clock deadline becomes a budget on the monotonic clock.
        let monotonicDeadline = deadline.map { uptime() + $0.timeIntervalSinceNow }
        return prepare(pid: pid, attributes: attrs, deadline: monotonicDeadline) { name in
            AXUIElementSetAttributeValue(app, name as CFString, kCFBooleanTrue) == .success
        }
    }

    /// The pid is marked prepared (with the time) only when EVERY attribute
    /// set was attempted (a deadline that cut the loop short leaves it
    /// unprepared, to retry) and at least one succeeded.
    /// `now` is read AFTER the sets, so the settle starts once the app was
    /// actually asked to build its tree.
    /// `deadline` is on the same monotonic clock as `now` (uptime seconds).
    static func prepare(pid: pid_t, attributes: [String], deadline: TimeInterval?, state: State = .shared,
                        now: () -> TimeInterval = uptime, set: (String) -> Bool) -> Bool {
        guard !isPrepared(pid, state: state) else { return false }
        var any = false
        for name in attributes {
            if let deadline, now() >= deadline { return false }
            if set(name) { any = true }
        }
        guard any else { return false }
        return state.markEnabled(pid, at: now())
    }

    /// May this perceive send an image for `pid`? Native apps: yes. Chromium /
    /// Electron: only once the tree was enabled AND has had `settleSeconds` to
    /// build (an enable that failed, or never ran, means no image).
    static func isTreeReady(pid: pid_t, kind: AppKind, state: State = .shared, now: TimeInterval = uptime()) -> Bool {
        guard kind != .native else { return true }
        guard let since = state.enabledSince(pid) else { return false }
        return now - since >= settleSeconds
    }

    static func isTreeReady(pid: pid_t) -> Bool {
        isTreeReady(pid: pid, kind: kind(pid: pid))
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
