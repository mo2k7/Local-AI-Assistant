//
//  PlanReviewTree.swift
//  AIAgentUI
//
//  Plan review 1b (redesign T04): the Tree view's Before and After columns, as flat rows
//  (the prototype's `tree()` + `flat()`). Pure: built from the plan's paths only.
//

import Foundation

enum PlanReviewTree {
    enum Side: String, Hashable, Sendable { case before, after }

    enum Badge: Equatable, Sendable {
        case new, toTrash, copied(Int), renamed, copy

        var text: String {
            switch self {
            case .new: return "New"
            case .toTrash: return "To Trash"
            case .copied(let n): return "Copied ×\(n)"
            case .renamed: return "Renamed"
            case .copy: return "Copy"
            }
        }
    }

    struct Row: Identifiable, Equatable, Sendable {
        let id: String
        let depth: Int
        let name: String
        let isFolder: Bool
        let isRoot: Bool
        let isOpen: Bool
        /// The change a file row stands for.
        let changeID: Int?
        /// Files below a folder.
        let count: Int?
        let badge: Badge?
        /// "→ PHYS 210" on the Before side.
        let trailing: String?
        let isTrash: Bool
        let struck: Bool
        /// A file that stays where it is (a copy's original).
        let stays: Bool
        /// An include checkbox is drawn (After side: group folders and moved files).
        let hasCheckbox: Bool
        /// "Show N more".
        let moreCount: Int?
    }

    /// Rows shown before "Show N more" (the prototype's cap).
    static let rowCap = 90

    // MARK: Building

    private final class Node {
        let key: String
        let name: String
        let isFolder: Bool
        let path: String?
        var children: [String: Node] = [:]
        var order: [String] = []
        var count = 0
        var entry: Entry?

        init(key: String, name: String, isFolder: Bool, path: String?) {
            self.key = key
            self.name = name
            self.isFolder = isFolder
            self.path = path
        }

        func child(_ key: String, name: String, isFolder: Bool, path: String?) -> Node {
            if let node = children[key] { return node }
            let node = Node(key: key, name: name, isFolder: isFolder, path: path)
            children[key] = node
            order.append(key)
            return node
        }
    }

    private struct Entry {
        let change: PlanReviewChange
        let stays: Bool
    }

    /// The After column's base: the folder holding the sources and the destinations.
    static func afterBase(_ plan: PlanReviewPlan) -> String {
        PlanReviewPlan.commonAncestor([plan.sourceRoot, plan.destinationRoot ?? plan.sourceRoot])
    }

    /// Every destination folder and its ancestors below the After base (for "New" badges).
    static func ancestorFolders(of plan: PlanReviewPlan) -> Set<String> {
        let base = afterBase(plan)
        var folders: Set<String> = []
        for change in plan.changes where change.category != .trash {
            guard let destination = change.destinationPath else { continue }
            var folder = (destination as NSString).deletingLastPathComponent
            while PlanReviewPlan.isInside(folder, base), folder != base, folder != "/" {
                folders.insert(folder)
                folder = (folder as NSString).deletingLastPathComponent
            }
        }
        return folders
    }

    private static func build(side: Side, plan: PlanReviewPlan, changes: [PlanReviewChange]) -> Node {
        let base = side == .before ? plan.sourceRoot : afterBase(plan)
        let root = Node(key: "", name: ApprovalDisplayText.visible((base as NSString).lastPathComponent),
                        isFolder: true, path: base)

        func insert(folderPath: String, file: String, entry: Entry, fileKey: String) {
            var node = root
            root.count += 1
            let relative = PlanReviewPlan.relative(folderPath, to: base)
            var path = base
            for part in relative.split(separator: "/", omittingEmptySubsequences: true) {
                path = (path as NSString).appendingPathComponent(String(part))
                node = node.child(path, name: ApprovalDisplayText.visible(String(part)), isFolder: true, path: path)
                node.count += 1
            }
            let leaf = node.child(fileKey, name: file, isFolder: false, path: nil)
            leaf.entry = entry
        }

        func insertTrash(_ change: PlanReviewChange) {
            root.count += 1
            let trash = root.child("~trash", name: "Trash", isFolder: true, path: nil)
            trash.count += 1
            let leaf = trash.child("t\(change.id)", name: change.beforeName, isFolder: false, path: nil)
            leaf.entry = Entry(change: change, stays: false)
        }

        var seenSources: Set<String> = []
        for change in changes {
            let sourceDir = (change.sourcePath as NSString).deletingLastPathComponent
            switch side {
            case .before:
                guard seenSources.insert(change.sourcePath).inserted else { continue }
                insert(folderPath: sourceDir, file: change.beforeName,
                       entry: Entry(change: change, stays: false), fileKey: "b" + change.sourcePath)
            case .after:
                if change.category == .trash {
                    insertTrash(change)
                    continue
                }
                if change.category == .copy, seenSources.insert(change.sourcePath).inserted {
                    insert(folderPath: sourceDir, file: change.beforeName,
                           entry: Entry(change: change, stays: true), fileKey: "s" + change.sourcePath)
                }
                let destination = change.destinationPath ?? change.sourcePath
                insert(folderPath: (destination as NSString).deletingLastPathComponent, file: change.afterName,
                       entry: Entry(change: change, stays: false), fileKey: "c\(change.id)")
            }
        }
        return root
    }

    // MARK: Rows

    static func defaultOpen(side: Side, plan: PlanReviewPlan, changes: [PlanReviewChange]) -> Set<String> {
        let root = build(side: side, plan: plan, changes: changes)
        var open: Set<String> = []
        func walk(_ node: Node, depth: Int) {
            for key in node.order {
                guard let child = node.children[key], child.isFolder else { continue }
                // Small plans open everything; large ones open the first level on the After side.
                if changes.count <= 60 || (side == .after && depth == 1) { open.insert(key) }
                walk(child, depth: depth + 1)
            }
        }
        walk(root, depth: 1)
        return open
    }

    static func rows(
        side: Side, plan: PlanReviewPlan, changes: [PlanReviewChange], open: Set<String>,
        existingFolders: Set<String>?, showAll: Bool
    ) -> [Row] {
        let root = build(side: side, plan: plan, changes: changes)
        let groupPaths = Set(plan.groups.compactMap(\.path))
        var copies: [String: Int] = [:]
        for change in changes where change.category == .copy { copies[change.sourcePath, default: 0] += 1 }

        var out: [Row] = [Row(
            id: side.rawValue + ":root", depth: 0, name: root.name, isFolder: true, isRoot: true, isOpen: true,
            changeID: nil, count: root.count, badge: nil, trailing: nil, isTrash: false, struck: false,
            stays: false, hasCheckbox: false, moreCount: nil)]

        func sorted(_ node: Node) -> [Node] {
            node.order.compactMap { node.children[$0] }.sorted { a, b in
                let ta = a.key == "~trash", tb = b.key == "~trash"
                if ta != tb { return tb }
                if a.isFolder != b.isFolder { return a.isFolder }
                return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
        }

        func walk(_ node: Node, depth: Int) {
            for child in sorted(node) {
                if child.isFolder {
                    let isOpen = open.contains(child.key)
                    let isTrash = child.key == "~trash"
                    let isNew = side == .after && !isTrash && child.path.map { path in
                        existingFolders.map { !$0.contains(path) } ?? false
                    } ?? false
                    out.append(Row(
                        id: side.rawValue + ":" + child.key, depth: depth, name: child.name, isFolder: true,
                        isRoot: false, isOpen: isOpen, changeID: nil, count: child.count,
                        badge: isNew ? .new : nil, trailing: nil, isTrash: isTrash, struck: false, stays: false,
                        hasCheckbox: side == .after && child.path.map(groupPaths.contains) == true,
                        moreCount: nil))
                    if isOpen { walk(child, depth: depth + 1) }
                } else if let entry = child.entry {
                    out.append(fileRow(side: side, key: child.key, name: child.name, depth: depth,
                                       entry: entry, plan: plan, copies: copies))
                }
            }
        }
        walk(root, depth: 1)

        guard !showAll, out.count > rowCap else { return out }
        let extra = out.count - rowCap
        return Array(out.prefix(rowCap)) + [Row(
            id: side.rawValue + ":more", depth: 1, name: "Show \(extra) more", isFolder: false, isRoot: false,
            isOpen: false, changeID: nil, count: nil, badge: nil, trailing: nil, isTrash: false, struck: false,
            stays: false, hasCheckbox: false, moreCount: extra)]
    }

    private static func fileRow(
        side: Side, key: String, name: String, depth: Int, entry: Entry, plan: PlanReviewPlan,
        copies: [String: Int]
    ) -> Row {
        let change = entry.change
        var badge: Badge?
        var trailing: String?
        var struck = false
        var isTrash = false
        switch side {
        case .before:
            switch change.category {
            case .trash:
                struck = true
                isTrash = true
                badge = .toTrash
            case .copy:
                badge = .copied(copies[change.sourcePath] ?? 0)
            case .move, .rename:
                trailing = "→ " + (plan.group(change.groupKey)?.shortLabel ?? "")
            }
        case .after:
            if !entry.stays {
                switch change.category {
                case .rename: badge = .renamed
                case .copy: badge = .copy
                case .trash: isTrash = true
                case .move: break
                }
            }
        }
        return Row(
            id: side.rawValue + ":" + key, depth: depth, name: name, isFolder: false, isRoot: false, isOpen: false,
            changeID: change.id, count: nil, badge: badge, trailing: trailing, isTrash: isTrash, struck: struck,
            stays: entry.stays, hasCheckbox: side == .after && !entry.stays, moreCount: nil)
    }
}
