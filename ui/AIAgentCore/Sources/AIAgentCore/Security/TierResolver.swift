// TierResolver.swift
// Part of AIAgentCore — Phase 1 of the Siri App Intents redesign.
// See docs/superpowers/specs/2026-04-16-siri-intents-design.md §7.4.
//
// Resolves the final `SecurityTier` for a pending tool call by starting from
// the tool schema's declared default tier and applying six modifiers:
//
// 1. Path sensitivity       (+1 tier)
// 2. Bulk threshold         (+1 tier)
// 3. Irreversibility        (→ t4)
// 4. Already-granted resource (→ t0)
// 5. Session-scoped grant    (→ t0)
// 6. First-use-in-session    (raise to at least t1)
//
// Modifiers compose additively, capped at t4. Grant-hit modifiers (4/5)
// short-circuit the rest so a satisfied call proceeds silently.

import Foundation

// MARK: - Schema loader contracts

/// Upgrade rules for a tool, parsed from the schema's `security.upgrade_when`
/// block. All fields are optional — the resolver treats missing values as
/// "no modifier for this dimension".
public struct SchemaUpgradeRules: Codable, Sendable, Equatable, Hashable {
    /// Number of affected items above which the tool's tier is raised by one.
    public let bulkThreshold: Int?
    /// Actions that force the tier to `t4` regardless of base tier.
    public let irreversibleActions: [String]
    /// Regex patterns (treated as case-insensitive substrings) matched against
    /// any arg value that looks like a filesystem path or URL.
    public let sensitivePatterns: [String]

    public init(
        bulkThreshold: Int? = nil,
        irreversibleActions: [String] = [],
        sensitivePatterns: [String] = []
    ) {
        self.bulkThreshold = bulkThreshold
        self.irreversibleActions = irreversibleActions
        self.sensitivePatterns = sensitivePatterns
    }
}

/// Abstraction the `TierResolver` uses to look up per-tool schema fields.
/// Injected so tests can stub schema lookups without touching JSON files.
public protocol SchemaLoader: Sendable {
    /// Default declared tier for `tool`, or `nil` if the schema has no
    /// `security.tier` block. The resolver falls back to `.t2` (conservative
    /// default) when `nil` is returned.
    func defaultTier(for tool: String) -> SecurityTier?
    /// Upgrade rules for `tool`, or `nil` if the schema has no
    /// `security.upgrade_when` block.
    func upgradeRules(for tool: String) -> SchemaUpgradeRules?
}

// MARK: - Default (in-memory) schema loader

/// Built-in schema loader used by the production `TierResolver`.
///
/// Loads tier + upgrade rules from `schemas/*.json` at the given directory on
/// first use, then memoises them. Falls back to a hard-coded mapping (spec
/// §7.2) when a schema file is unavailable at runtime — this matters for the
/// Siri extension target, which cannot reliably ship the `schemas/` folder.
public final class DefaultSchemaLoader: SchemaLoader, @unchecked Sendable {

    /// Canonical tier mapping per spec §7.2 — used as the fallback when the
    /// schema files aren't bundled in the extension target.
    static let fallbackTierMap: [String: SecurityTier] = [
        "search_files": .t0,
        "read_document": .t0,
        "browse_web": .t0,
        "read_screen": .t3,
        "plan_ops": .t0,
        "planner": .t0,
        "apply_ops": .t3,
        "open_item": .t2,
        "create_dir": .t2,
        "create_directory": .t2,
        "gen_image": .t1,
        "generate_image": .t1,
        "manage_notes": .t1,       // create baseline; actions upgrade dynamically
        "manage_notes.read": .t0,
        "manage_notes.create": .t1,
        "manage_notes.update": .t2,
        "manage_notes.delete": .t3,
        "metadata": .t0,
        // The shell tool (schemas/shell.json): T2. The backend splits it by its
        // T0 action class (`shell:read_only` / `shell:risky` grants) and cards
        // risky runs itself; nothing here composes those keys today, so both
        // stay at T2 and can never lower the tool's tier.
        "shell": .t2,
        "shell.read_only": .t2,
        "shell.risky": .t2,
    ]

    /// Fallback upgrade rules — mirrors the JSON schema contents for tools
    /// that declare bulk/irreversible/path-sensitivity upgrades.
    static let fallbackUpgradeRules: [String: SchemaUpgradeRules] = [
        "apply_ops": SchemaUpgradeRules(
            bulkThreshold: 10,
            irreversibleActions: ["hard_delete", "overwrite"],
            sensitivePatterns: [
                "^~/Library/", "\\.env$", "id_rsa", "^/System/",
                "^~/\\.ssh", "\\.keychain$",
            ]
        ),
        "search_files": SchemaUpgradeRules(
            sensitivePatterns: [
                "^~/Library/", "\\.env$", "id_rsa", "^/System/",
                "^~/\\.ssh", "\\.keychain$",
            ]
        ),
        "read_document": SchemaUpgradeRules(
            sensitivePatterns: [
                "^~/Library/", "\\.env$", "id_rsa", "^/System/",
                "^~/\\.ssh", "\\.keychain$",
            ]
        ),
        "browse_web": SchemaUpgradeRules(),
        "create_dir": SchemaUpgradeRules(),
        "create_directory": SchemaUpgradeRules(),
    ]

    private let schemasDirectory: URL?
    private let lock = NSLock()
    private var tierCache: [String: SecurityTier] = [:]
    private var rulesCache: [String: SchemaUpgradeRules] = [:]
    private var loaded: Set<String> = []

    public init(schemasDirectory: URL? = nil) {
        self.schemasDirectory = schemasDirectory
    }

    public func defaultTier(for tool: String) -> SecurityTier? {
        loadIfNeeded(tool: tool)
        lock.lock(); defer { lock.unlock() }
        if let t = tierCache[tool] { return t }
        return Self.fallbackTierMap[tool]
    }

    public func upgradeRules(for tool: String) -> SchemaUpgradeRules? {
        loadIfNeeded(tool: tool)
        lock.lock(); defer { lock.unlock() }
        if let r = rulesCache[tool] { return r }
        return Self.fallbackUpgradeRules[tool]
    }

    private func loadIfNeeded(tool: String) {
        lock.lock()
        if loaded.contains(tool) { lock.unlock(); return }
        loaded.insert(tool)
        lock.unlock()

        guard let dir = schemasDirectory else { return }
        let url = dir.appendingPathComponent("\(tool).json")
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        guard let data = try? Data(contentsOf: url) else { return }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return
        }
        guard let security = obj["security"] as? [String: Any] else { return }

        lock.lock(); defer { lock.unlock() }

        if let rawTier = security["tier"] as? String {
            if let tier = SecurityTier(jsonValue: rawTier) {
                tierCache[tool] = tier
            }
        }

        if let upgrade = security["upgrade_when"] as? [String: Any] {
            let bulkThreshold = upgrade["bulk_threshold"] as? Int
            let irreversible = upgrade["irreversible_actions"] as? [String] ?? []
            var sensitive: [String] = []
            if let pp = upgrade["path_patterns"] as? [String: Any],
               let arr = pp["sensitive"] as? [String] {
                sensitive = arr
            } else if let arr = upgrade["sensitive_patterns"] as? [String] {
                sensitive = arr
            }
            rulesCache[tool] = SchemaUpgradeRules(
                bulkThreshold: bulkThreshold,
                irreversibleActions: irreversible,
                sensitivePatterns: sensitive
            )
        }
    }
}

fileprivate extension SecurityTier {
    /// Accepts `"T0"`, `"t0"`, etc. — schemas use uppercase, the Swift enum
    /// uses lowercase raw values.
    init?(jsonValue raw: String) {
        let normalised = raw.lowercased()
        self.init(rawValue: normalised)
    }
}

// MARK: - TierResolver

/// Tracks per-session "first-use-in-session" state across resolver calls.
/// Thread-safe; shared between the process's single `TierResolver` instance
/// and (optionally) injected by tests.
public final class SessionUsageTracker: @unchecked Sendable {
    private var seen: [UUID: Set<String>] = [:]
    private let lock = NSLock()
    public init() {}

    /// Returns `true` if `tool` has not been seen in `session` before — and
    /// records it as seen on this call.
    public func isFirstUse(tool: String, session: UUID) -> Bool {
        lock.lock(); defer { lock.unlock() }
        var used = seen[session] ?? []
        let firstUse = !used.contains(tool)
        used.insert(tool)
        seen[session] = used
        return firstUse
    }

    /// Peek without recording — used by tests that want to check state.
    public func peekFirstUse(tool: String, session: UUID) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let used = seen[session] ?? []
        return !used.contains(tool)
    }

    public func reset() {
        lock.lock(); defer { lock.unlock() }
        seen.removeAll()
    }
}

/// Composes a tool schema's default tier with six runtime modifiers (§7.4).
public struct TierResolver: Sendable {
    /// Conservative default when a schema has no declared tier (and the
    /// fallback map doesn't know the tool either).
    public static let defaultFallbackTier: SecurityTier = .t2

    /// Ceiling applied at the end of resolution — no tier is ever emitted
    /// beyond `.t4`.
    public static let ceiling: SecurityTier = .t4

    private let grantStore: GrantStore
    private let schemaLoader: SchemaLoader
    private let sessionTracker: SessionUsageTracker

    public init(
        grantStore: GrantStore = .shared,
        schemaLoader: SchemaLoader = DefaultSchemaLoader(),
        sessionTracker: SessionUsageTracker = SessionUsageTracker()
    ) {
        self.grantStore = grantStore
        self.schemaLoader = schemaLoader
        self.sessionTracker = sessionTracker
    }

    /// Resolve the effective security tier for a tool call.
    ///
    /// Returns the final tier after applying the six modifiers. Callers should
    /// treat `.t0` results as "proceed without attestation"; anything `>=.t1`
    /// requires a user-facing attestation flow.
    public func resolveTier(
        tool: String,
        args: [String: Any],
        sessionID: UUID,
        recordFirstUse: Bool = true
    ) async -> SecurityTier {
        // 0. Base tier from schema.
        let base = schemaLoader.defaultTier(for: tool) ?? Self.defaultFallbackTier
        var current = base
        let rules = schemaLoader.upgradeRules(for: tool)

        // 3. Irreversibility — check early so it can force `.t4` regardless
        //    of what other modifiers would do.
        if let rules = rules, irreversibleActionPresent(args: args, actions: rules.irreversibleActions) {
            current = .t4
        }

        // 1. Path sensitivity (+1).
        if let rules = rules, !rules.sensitivePatterns.isEmpty,
           sensitivePathPresent(args: args, patterns: rules.sensitivePatterns) {
            current = Self.step(current, by: 1)
        }

        // 2. Bulk threshold (+1).
        if let rules = rules, let threshold = rules.bulkThreshold,
           bulkOver(threshold: threshold, args: args) {
            current = Self.step(current, by: 1)
        }

        // Cap before grant checks — exceeding t4 is always clamped.
        current = min(current, Self.ceiling)

        // 4. Already-granted resource → downgrade to .t0.
        if let resource = resolveResource(tool: tool, args: args) {
            if let _ = grantStore.findMatching(tool: tool, resource: resource, sessionID: sessionID) {
                return .t0
            }
        }

        // 5. Session-scoped grant → downgrade via sessionScopedGrantExists.
        if sessionScopedGrantExists(tool: tool, sessionID: sessionID, args: args) {
            return .t0
        }

        // 6. First-use-in-session → raise to at least .t1.
        let firstUse: Bool
        if recordFirstUse {
            firstUse = sessionTracker.isFirstUse(tool: tool, session: sessionID)
        } else {
            firstUse = sessionTracker.peekFirstUse(tool: tool, session: sessionID)
        }
        if firstUse && current == .t0 {
            current = .t1
        }

        return min(current, Self.ceiling)
    }

    // MARK: - Modifier helpers

    /// Scans likely path-bearing args for any match against the sensitive
    /// pattern list. Patterns are treated as anchored regexes (as written in
    /// the schema); falls back to case-insensitive substring match when the
    /// regex doesn't compile.
    func sensitivePathPresent(args: [String: Any], patterns: [String]) -> Bool {
        let values = collectStringValues(from: args)
        for value in values {
            for pattern in patterns {
                if regexMatch(value: value, pattern: pattern) { return true }
                // Substring fallback for literal fragments.
                if value.range(of: pattern, options: [.caseInsensitive]) != nil {
                    return true
                }
            }
        }
        return false
    }

    /// Detects an irreversible action declared in the tool args. Checks
    /// `action`, `op`, `operation` keys plus a top-level `operations` array
    /// (used by `apply_ops`).
    func irreversibleActionPresent(args: [String: Any], actions: [String]) -> Bool {
        guard !actions.isEmpty else { return false }
        let set = Set(actions.map { $0.lowercased() })

        for key in ["action", "op", "operation", "mode"] {
            if let v = args[key] as? String, set.contains(v.lowercased()) {
                return true
            }
        }
        if let ops = args["operations"] as? [Any] {
            for op in ops {
                if let dict = op as? [String: Any] {
                    for key in ["action", "op", "operation", "mode"] {
                        if let v = dict[key] as? String, set.contains(v.lowercased()) {
                            return true
                        }
                    }
                } else if let s = op as? String, set.contains(s.lowercased()) {
                    return true
                }
            }
        }
        return false
    }

    /// Determines whether the declared bulk threshold has been exceeded.
    /// Inspects `operations`, `items`, `paths`, `urls`, `note_ids` arrays.
    func bulkOver(threshold: Int, args: [String: Any]) -> Bool {
        for key in ["operations", "items", "paths", "urls", "note_ids", "targets"] {
            if let arr = args[key] as? [Any], arr.count > threshold {
                return true
            }
        }
        // Also allow an explicit count arg.
        if let count = args["affected_count"] as? Int, count > threshold {
            return true
        }
        return false
    }

    /// Best-effort derivation of the resource identifier from a tool's args.
    /// Used for the grant-hit shortcut (modifier 4).
    public func resolveResource(tool: String, args: [String: Any]) -> ResourceIdentifier? {
        // Plan-bound grants win when a plan ID is present.
        if let planRaw = args["plan_id"] as? String, let uuid = UUID(uuidString: planRaw) {
            return .planID(uuid)
        }
        if tool.hasPrefix("manage_notes") {
            if let noteID = args["note_id"] as? String { return .note(id: noteID) }
            if let id = args["id"] as? String { return .note(id: id) }
        }
        if tool == "browse_web" {
            if let url = args["url"] as? String, let domain = Self.domain(fromURL: url) {
                return .domain(domain)
            }
            if let urls = args["urls"] as? [String], let first = urls.first,
               let domain = Self.domain(fromURL: first) {
                return .domain(domain)
            }
        }
        if let folder = args["folder"] as? String { return .folder(folder) }
        if let folder = args["folder_hint"] as? String, !folder.isEmpty {
            return .folder(folder)
        }
        if let path = args["path"] as? String {
            // Heuristic: a trailing slash implies folder, else filePath.
            return path.hasSuffix("/") ? .folder(path) : .filePath(path)
        }
        if let dir = args["directory"] as? String { return .folder(dir) }
        return nil
    }

    /// Scans all active grants for the session and returns true if any
    /// session-scoped grant matches the tool name. Narrower than the "same
    /// resource" check in modifier 4 — this is the spec's §7.4 modifier 5.
    func sessionScopedGrantExists(tool: String, sessionID: UUID, args: [String: Any]) -> Bool {
        let active = grantStore.activeGrants(for: sessionID)
        guard !active.isEmpty else { return false }
        // Restrict to session-scoped grants whose tool matches.
        let resource = resolveResource(tool: tool, args: args)
        for grant in active where grant.scope == .session && grant.reason.tool == tool {
            if let resource = resource, grant.reason.resource.lookupKey == resource.lookupKey {
                return true
            }
            // Session grants without a resource match still count — the LLM
            // asked for "this session" coverage.
            if resource == nil { return true }
        }
        return false
    }

    // MARK: - Static helpers

    static func step(_ tier: SecurityTier, by delta: Int) -> SecurityTier {
        let current: Int = {
            switch tier {
            case .t0: return 0
            case .t1: return 1
            case .t2: return 2
            case .t3: return 3
            case .t4: return 4
            }
        }()
        let next = min(max(current + delta, 0), 4)
        switch next {
        case 0: return .t0
        case 1: return .t1
        case 2: return .t2
        case 3: return .t3
        default: return .t4
        }
    }

    static func domain(fromURL raw: String) -> String? {
        guard let url = URL(string: raw), let host = url.host, !host.isEmpty else {
            return nil
        }
        return host
    }

    private func regexMatch(value: String, pattern: String) -> Bool {
        guard let regex = try? NSRegularExpression(
            pattern: pattern,
            options: [.caseInsensitive]
        ) else {
            return false
        }
        let range = NSRange(value.startIndex..<value.endIndex, in: value)
        return regex.firstMatch(in: value, options: [], range: range) != nil
    }

    /// Flattens all string values from a nested arg dictionary.
    private func collectStringValues(from dict: [String: Any]) -> [String] {
        var out: [String] = []
        func walk(_ any: Any) {
            if let s = any as? String { out.append(s); return }
            if let arr = any as? [Any] { for v in arr { walk(v) }; return }
            if let d = any as? [String: Any] { for v in d.values { walk(v) }; return }
        }
        walk(dict)
        return out
    }
}
