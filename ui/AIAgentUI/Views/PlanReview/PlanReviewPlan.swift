//
//  PlanReviewPlan.swift
//  AIAgentUI
//
//  Plan review 1b (redesign T04): the pure data layer.
//
//  Where the data comes from today (BACKEND.md R4):
//  - `files action=propose` arrives as a `ToolCall` named "files". Its `arguments.ops` are the
//    ops the agent proposed (`{op, from, to, overwrite_policy}`), complete. Its `result` is the
//    backend's markdown summary (diff lines, then "Plan: `plan-…`"), cut at 1,200 characters,
//    so the plan id may be missing; `plan_ready` ("Plan ready: plan-…") carries it too.
//  - `files action=apply` raises the T0 card "Apply file changes". Its `detail` is the exact,
//    digest-pinned diff (`MOVE "src" → "dest" (conflict: fail)`, `DELETE "src" → Trash`),
//    one line per op. Approve answers that card, so when it is pending the window shows the
//    card's ops: what you see is exactly what Approve allows.
//  - There is no per-op "why", no exclusion and no revision IPC (R4).
//
//  Nothing here touches the disk. Display strings go through `ApprovalDisplayText.visible`
//  (agent-sourced paths can carry bidi or zero-width characters).
//

import Foundation

// MARK: - Ops

/// One op as the backend names it.
enum PlanReviewOpKind: String, Equatable, Hashable, Sendable, CaseIterable {
    case move, rename, copy, delete
}

/// One file operation of a plan: raw paths, never display-escaped.
struct PlanReviewOp: Equatable, Hashable, Sendable {
    let kind: PlanReviewOpKind
    let source: String
    let destination: String?
    /// `fail` | `rename` | `overwrite` (the backend default is `fail`).
    let overwritePolicy: String

    init(kind: PlanReviewOpKind, source: String, destination: String?, overwritePolicy: String = "fail") {
        self.kind = kind
        self.source = source
        self.destination = destination
        self.overwritePolicy = overwritePolicy
    }

    /// The backend rates a plan high when anything is deleted or overwritten
    /// (`FileChanges.review`): the existing destination goes to the Trash.
    var isHighRisk: Bool { kind == .delete || overwritePolicy == "overwrite" }
}

/// Where the window's ops came from.
enum PlanReviewSource: Equatable, Sendable {
    /// The `files propose` call (the agent's proposal).
    case proposal
    /// The pending "Apply file changes" card: exactly what Approve allows.
    case applyCard
}

/// A proposed plan read from the live `files propose` tool call.
struct PlanReviewProposal: Equatable, Sendable {
    /// `plan-<12 hex>` when the result text or `plan_ready` carried it.
    var planID: String?
    let ops: [PlanReviewOp]
    /// When the agent proposed it (the tool call's timestamp).
    let proposedAt: Date

    init(planID: String?, ops: [PlanReviewOp], proposedAt: Date) {
        self.planID = planID
        self.ops = ops
        self.proposedAt = proposedAt
    }
}

// MARK: - Parsing

enum PlanReviewParser {
    static let applyCardTitle = "Apply file changes"

    /// A `files action=propose` call that finished with a result.
    static func isPlanProposal(_ toolCall: ToolCall) -> Bool {
        toolCall.name == "files" && string(toolCall.arguments["action"]) == "propose"
            && toolCall.status == .success
    }

    /// The pending T0 card `files apply` raises ("Apply file changes").
    static func isFilesApplyCard(_ toolCall: ToolCall) -> Bool {
        toolCall.name == "files" && toolCall.isApprovalRequest && toolCall.status == .pending
            && toolCall.approvalTitle == applyCardTitle
    }

    /// The `files action=apply` call itself (it runs after the card is answered).
    static func isFilesApply(_ toolCall: ToolCall) -> Bool {
        toolCall.name == "files" && string(toolCall.arguments["action"]) == "apply"
    }

    /// The proposal in a live `files propose` call. `planID` is the id from `plan_ready`
    /// (`RunEvent.planProposed`) when the caller has it; otherwise it is read from the result.
    static func proposal(from toolCall: ToolCall, planID: String? = nil) -> PlanReviewProposal? {
        guard isPlanProposal(toolCall), case .array(let items)? = toolCall.arguments["ops"] else {
            return nil
        }
        var ops: [PlanReviewOp] = []
        for item in items {
            guard case .dictionary(let fields) = item,
                  let kindRaw = string(fields["op"])?.lowercased(),
                  let kind = PlanReviewOpKind(rawValue: kindRaw),
                  let source = string(fields["from"]) ?? string(fields["src"]),
                  !source.isEmpty else { return nil }
            let destination = string(fields["to"]) ?? string(fields["dest"])
            if kind != .delete && (destination ?? "").isEmpty { return nil }
            ops.append(PlanReviewOp(
                kind: kind, source: source, destination: kind == .delete ? nil : destination,
                overwritePolicy: string(fields["overwrite_policy"]) ?? "fail"))
        }
        guard !ops.isEmpty else { return nil }
        let id = planID ?? toolCall.result.flatMap(Self.planID(in:))
        return PlanReviewProposal(planID: id, ops: ops, proposedAt: toolCall.timestamp)
    }

    /// The last `plan-<12 hex>` in a text (the result ends with "Plan: `plan-…`").
    static func planID(in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: "plan-[0-9a-f]{12}") else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.matches(in: text, range: range).last,
              let found = Range(match.range, in: text) else { return nil }
        return String(text[found])
    }

    /// The ops in the apply card's `detail` (`FileChanges.diff_lines`), or nil when any line
    /// can't be read. Nil means the window can't show exactly what Approve allows.
    static func ops(fromApplyDetail detail: String) -> [PlanReviewOp]? {
        let lines = detail.split(separator: "\n", omittingEmptySubsequences: true)
        guard !lines.isEmpty else { return nil }
        var ops: [PlanReviewOp] = []
        for line in lines {
            guard let op = op(fromDiffLine: line) else { return nil }
            ops.append(op)
        }
        return ops
    }

    /// `MOVE "src" → "dest" (conflict: fail)` or `DELETE "src" → Trash`.
    static func op(fromDiffLine line: Substring) -> PlanReviewOp? {
        guard let space = line.firstIndex(of: " "),
              let kind = PlanReviewOpKind(rawValue: line[..<space].lowercased()) else { return nil }
        guard let parsedSource = jsonString(line[line.index(after: space)...]),
              let source = parsedSource.0 else { return nil }
        let afterSource = parsedSource.1
        let arrow = " → "
        guard afterSource.hasPrefix(arrow) else { return nil }
        let rest = afterSource.dropFirst(arrow.count)
        if kind == .delete {
            return rest == "Trash" ? PlanReviewOp(kind: .delete, source: source, destination: nil) : nil
        }
        guard let parsedDestination = jsonString(rest),
              let destination = parsedDestination.0 else { return nil }
        let afterDestination = parsedDestination.1
        let prefix = " (conflict: ", suffix = ")"
        guard afterDestination.hasPrefix(prefix), afterDestination.hasSuffix(suffix) else { return nil }
        let policy = afterDestination.dropFirst(prefix.count).dropLast(suffix.count)
        guard ["fail", "rename", "overwrite"].contains(String(policy)) else { return nil }
        return PlanReviewOp(kind: kind, source: source, destination: destination,
                            overwritePolicy: String(policy))
    }

    /// Whether the card's ops are the proposal's ops: same count, kinds and names, in order.
    /// Paths are compared by name because the card's are normalized by the backend.
    static func cardMatchesProposal(_ card: [PlanReviewOp], _ proposal: [PlanReviewOp]) -> Bool {
        guard card.count == proposal.count else { return false }
        return zip(card, proposal).allSatisfy { a, b in
            a.kind == b.kind && name(a.source) == name(b.source)
                && a.destination.map(name) == b.destination.map(name)
        }
    }

    // MARK: Private

    /// A JSON string literal (or `null`) at the start of `text`, and what follows it.
    private static func jsonString(_ text: Substring) -> (String?, Substring)? {
        if text.hasPrefix("null") { return (nil, text.dropFirst(4)) }
        guard text.first == "\"" else { return nil }
        var index = text.index(after: text.startIndex)
        var escaped = false
        while index < text.endIndex {
            let ch = text[index]
            if escaped {
                escaped = false
            } else if ch == "\\" {
                escaped = true
            } else if ch == "\"" {
                let literal = text[text.startIndex...index]
                guard let value = try? JSONSerialization.jsonObject(
                    with: Data(literal.utf8), options: .fragmentsAllowed) as? String else { return nil }
                return (value, text[text.index(after: index)...])
            }
            index = text.index(after: index)
        }
        return nil
    }

    private static func string(_ value: ArgumentValue?) -> String? {
        if case .string(let text)? = value { return text }
        return nil
    }

    private static func name(_ path: String) -> String {
        (path as NSString).lastPathComponent
    }
}

// MARK: - Apply outcome

/// How the `files apply` call ended, read from its result ("Applied: 3 | Failed: 0 | Skipped: 0").
struct PlanReviewApplyOutcome: Equatable, Sendable {
    struct Counts: Equatable, Sendable {
        let applied: Int
        let failed: Int
        let skipped: Int
    }

    enum Kind: Equatable, Sendable {
        /// The apply call finished. `nil` counts: its result couldn't be read.
        case applied(counts: Counts?)
        /// The apply call failed (denied, files changed since the proposal, …). Raw error text.
        case failed(String)
    }

    let kind: Kind
    /// From the answer to the end (`nil` when the window didn't see the answer).
    let elapsed: TimeInterval?
    /// The request that delivered the apply, including a parked chat replay. Its task event
    /// may still be queued when the tool call ends.
    var requestID: String? = nil

    static func parseCounts(_ text: String) -> Counts? {
        guard let regex = try? NSRegularExpression(
            pattern: #"Applied: (\d+) \| Failed: (\d+) \| Skipped: (\d+)"#) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, range: range) else { return nil }
        func group(_ i: Int) -> Int? {
            Range(match.range(at: i), in: text).flatMap { Int(text[$0]) }
        }
        guard let a = group(1), let f = group(2), let s = group(3) else { return nil }
        return Counts(applied: a, failed: f, skipped: s)
    }
}

// MARK: - Derived plan

/// The prototype's four change types (`op()` in the logic).
enum PlanReviewCategory: String, Equatable, Hashable, Sendable, CaseIterable {
    case move, rename, copy, trash
}

/// One change, ready to draw. Paths are raw; `display…` fields are escaped for display.
struct PlanReviewChange: Identifiable, Equatable, Hashable, Sendable {
    /// The op's index in the plan (stable for one plan).
    let id: Int
    let op: PlanReviewOp
    let category: PlanReviewCategory
    /// Absolute when the plan's path was (`~` expanded); what disk lookups use.
    let sourcePath: String
    let destinationPath: String?
    /// Source folder relative to the plan's source root, "" at the root. Display text.
    let beforeDir: String
    let beforeName: String
    /// The new name (display); the old name for Trash.
    let afterName: String
    /// `PlanReviewGroup.id` of the destination.
    let groupKey: String
    /// Sub-folder below the group ("Lectures"), "" at the group's root. Display text.
    let sub: String
    /// Why the agent proposed this change. Always nil from the live backend:
    /// STUB(T04): per-op reasons — BACKEND.md R4 (`plan.ready` ops[].why).
    let why: String?

    var renamed: Bool { category == .rename }
    var overwrites: Bool { op.overwritePolicy == "overwrite" }
}

/// A destination folder (the sidebar's rows) or the Trash.
struct PlanReviewGroup: Identifiable, Equatable, Hashable, Sendable {
    static let trashKey = "trash"
    let id: String
    /// Display label: the folder's name, or "Trash".
    let label: String
    /// Absolute folder path (nil for the Trash).
    let path: String?
    let count: Int
    var isTrash: Bool { id == Self.trashKey }

    /// The part before " – " ("PHYS 210" for "PHYS 210 – Thermal Physics"): the prototype's
    /// short folder name on row buttons and tree rows.
    var shortLabel: String {
        label.components(separatedBy: " – ").first.map { $0.isEmpty ? label : $0 } ?? label
    }
}

/// A plan's changes grouped the way the 1b window draws them.
struct PlanReviewPlan: Equatable, Sendable {
    let changes: [PlanReviewChange]
    /// Destination groups in sidebar order (folders by name, then the Trash).
    let groups: [PlanReviewGroup]
    /// The folder every source is in (display, `~`-abbreviated), e.g. "~/Documents/School".
    let sourceRootDisplay: String
    /// Its last path component, e.g. "School".
    let sourceRootName: String
    /// Absolute source root.
    let sourceRoot: String
    /// The folder the destination groups are in (absolute), e.g. ".../School/Fall 2026".
    let destinationRoot: String?
    /// Every non-Trash destination is inside `sourceRoot`.
    let staysInsideSourceRoot: Bool

    init(ops: [PlanReviewOp], home: String = NSHomeDirectory(), reasons: [Int: String] = [:]) {
        let sources = ops.map { Self.absolute($0.source, home: home) }
        let destinations = ops.map { $0.destination.map { Self.absolute($0, home: home) } }
        let sourceDirs = sources.map { ($0 as NSString).deletingLastPathComponent }
        let srcRoot = Self.commonAncestor(sourceDirs)
        let destDirs = zip(ops, destinations).compactMap { op, dest in
            op.kind == .delete ? nil : dest.map { ($0 as NSString).deletingLastPathComponent }
        }
        let distinctDestDirs = Set(destDirs)
        let destRoot: String? = destDirs.isEmpty ? nil
            : distinctDestDirs.count == 1 ? (destDirs[0] as NSString).deletingLastPathComponent
            : Self.commonAncestor(destDirs)

        var changes: [PlanReviewChange] = []
        var groupCounts: [String: Int] = [:]
        var groupInfo: [String: (label: String, path: String?)] = [:]
        for (index, op) in ops.enumerated() {
            let source = sources[index]
            let beforeName = (source as NSString).lastPathComponent
            let beforeDir = Self.relative(sourceDirs[index], to: srcRoot)
            let category: PlanReviewCategory
            var groupKey = PlanReviewGroup.trashKey
            var sub = ""
            var afterName = beforeName
            if op.kind == .delete {
                category = .trash
                groupInfo[groupKey] = ("Trash", nil)
            } else {
                let destination = destinations[index] ?? source
                afterName = (destination as NSString).lastPathComponent
                switch op.kind {
                case .copy: category = .copy
                default: category = afterName == beforeName ? .move : .rename
                }
                let destDir = (destination as NSString).deletingLastPathComponent
                let root = destRoot ?? destDir
                let parts = Self.relative(destDir, to: root)
                    .split(separator: "/", omittingEmptySubsequences: true).map(String.init)
                if let first = parts.first {
                    let path = (root as NSString).appendingPathComponent(first)
                    groupKey = "g:" + path
                    groupInfo[groupKey] = (first, path)
                    sub = parts.dropFirst().joined(separator: " / ")
                } else {
                    groupKey = "g:" + root
                    groupInfo[groupKey] = ((root as NSString).lastPathComponent, root)
                }
            }
            groupCounts[groupKey, default: 0] += 1
            changes.append(PlanReviewChange(
                id: index, op: op, category: category,
                sourcePath: source, destinationPath: destinations[index],
                beforeDir: ApprovalDisplayText.visible(beforeDir),
                beforeName: ApprovalDisplayText.visible(beforeName),
                afterName: ApprovalDisplayText.visible(afterName),
                groupKey: groupKey, sub: ApprovalDisplayText.visible(sub),
                why: reasons[index]))
        }
        let groups = groupInfo.map { key, info in
            PlanReviewGroup(id: key, label: ApprovalDisplayText.visible(info.label),
                            path: info.path, count: groupCounts[key] ?? 0)
        }.sorted { a, b in
            if a.isTrash != b.isTrash { return !a.isTrash }
            return a.label.localizedStandardCompare(b.label) == .orderedAscending
        }

        self.changes = changes
        self.groups = groups
        self.sourceRoot = srcRoot
        self.sourceRootName = ApprovalDisplayText.visible((srcRoot as NSString).lastPathComponent)
        self.sourceRootDisplay = ApprovalDisplayText.visible(Self.abbreviate(srcRoot, home: home))
        self.destinationRoot = destRoot
        self.staysInsideSourceRoot = zip(ops, destinations).allSatisfy { op, dest in
            op.kind == .delete || dest.map { Self.isInside($0, srcRoot) } ?? true
        }
    }

    // MARK: Counts

    var count: Int { changes.count }
    func count(_ category: PlanReviewCategory) -> Int { changes.filter { $0.category == category }.count }
    var trashCount: Int { count(.trash) }
    var overwriteCount: Int { changes.filter(\.overwrites).count }
    /// Same rule as the backend's apply card (`FileChanges.review`).
    var isHighRisk: Bool { changes.contains { $0.op.isHighRisk } }

    func group(_ key: String) -> PlanReviewGroup? { groups.first { $0.id == key } }
    var groupOrder: [String: Int] {
        Dictionary(uniqueKeysWithValues: groups.enumerated().map { ($1.id, $0) })
    }

    // MARK: Paths

    static func absolute(_ path: String, home: String) -> String {
        if path == "~" { return home }
        if path.hasPrefix("~/") { return home + String(path.dropFirst(1)) }
        return path
    }

    static func abbreviate(_ path: String, home: String) -> String {
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + String(path.dropFirst(home.count)) }
        return path
    }

    static func commonAncestor(_ paths: [String]) -> String {
        guard var common = paths.first.map(components) else { return "/" }
        for path in paths.dropFirst() {
            let parts = components(path)
            var n = 0
            while n < common.count, n < parts.count, common[n] == parts[n] { n += 1 }
            common = Array(common.prefix(n))
        }
        return common.isEmpty ? "/" : "/" + common.joined(separator: "/")
    }

    static func relative(_ path: String, to root: String) -> String {
        if path == root { return "" }
        let prefix = root == "/" ? "/" : root + "/"
        return path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : path
    }

    static func isInside(_ path: String, _ root: String) -> Bool {
        path == root || path.hasPrefix(root == "/" ? "/" : root + "/")
    }

    private static func components(_ path: String) -> [String] {
        path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
    }
}
