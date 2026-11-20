//
//  BestOfLandSheet.swift
//  AIAgentUI
//
//  Session 3, landing 2 (docs/mission-protocol.md §2 `bestof.diff`, `bestof.choose`): the chosen
//  best-of-N version's exact changes, made in its own copy, reviewed before they land in the
//  real folder. Land asks for Touch ID and sends the diff's digest, so only what is shown here
//  can land; Cancel lands nothing. Diffs are untrusted model output: shown as plain text only.
//

import SwiftUI

/// A version waiting for the owner's Land.
struct LandReview: Identifiable, Equatable, Sendable {
    let groupID: String
    let runID: RunID
    let label: String
    let task: String
    let diff: HeldDiff

    var id: String { "\(groupID)/\(runID)/\(diff.digest)" }
}

struct BestOfLandSheet: View {
    let review: LandReview
    let onLand: () -> Void
    let onCancel: () -> Void
    @State private var selected: String?
    @State private var expandedDiff: String?

    /// At most this many lines of one file's diff are shown (the rest is summarised).
    static let maxDiffLines = 400

    static func title(_ review: LandReview) -> String { "Land \(review.label)'s changes?" }

    static func countLine(_ diff: HeldDiff) -> String {
        let total = diff.changes.count
        var parts: [String] = []
        for kind in ["changed", "added", "deleted", "link"] {
            let count = diff.changes.filter { $0.kind == kind }.count
            if count > 0 { parts.append("\(count) \(kind == "link" ? (count == 1 ? "link" : "links") : kind)") }
        }
        let files = total == 1 ? "1 file" : "\(total) files"
        return parts.isEmpty ? "No changes" : "\(files): " + parts.joined(separator: ", ")
    }

    /// The path as shown: with its folder's name whenever the changes span more than one folder,
    /// so two files with the same path never look like one.
    static func displayPath(_ change: HeldChange, in diff: HeldDiff) -> String {
        let roots = Set(diff.changes.map(\.root))
        guard roots.count > 1 else { return ApprovalDisplayText.visible(change.relative) }
        let folder = (change.root as NSString).lastPathComponent
        let sharedName = roots.contains { $0 != change.root && ($0 as NSString).lastPathComponent == folder }
        return ApprovalDisplayText.visible((sharedName ? change.root : folder) + "/" + change.relative)
    }

    static func symbol(_ kind: String) -> String {
        switch kind {
        case "added": return "plus"
        case "deleted": return "trash"
        case "link": return "link"
        default: return "pencil"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: Self.title(review)).font(Theme.Fonts.sheetTitle).foregroundStyle(Theme.fg1)
                Text(verbatim: review.task).font(Theme.Fonts.secondaryBody).foregroundStyle(Theme.fg2).lineLimit(2)
                Text(verbatim: Self.countLine(review.diff)).font(Theme.Fonts.caption).foregroundStyle(Theme.fg2)
            }
            if review.diff.truncated {
                Label("More than 500 changes: too many to review here, so they can't land.",
                      systemImage: "exclamationmark.triangle")
                    .font(Theme.Fonts.caption)
                    .foregroundStyle(Theme.warning.ink)
            }
            HStack(alignment: .top, spacing: 10) {
                List(review.diff.changes, id: \.key, selection: $selected) { change in
                    let path = Self.displayPath(change, in: review.diff)
                    HStack(spacing: 6) {
                        Image(systemName: Self.symbol(change.kind)).foregroundStyle(Theme.fg2)
                            .accessibilityHidden(true)
                        Text(verbatim: path).font(Theme.Fonts.caption).lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .help(ApprovalDisplayText.visible(change.root + "/" + change.relative))
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(Text(verbatim: "\(change.kind), \(path)"))
                }
                .frame(width: 220)
                diffPane
            }
            .frame(minHeight: 260)
            Text("The changes go to your real folder with undo, after Touch ID. Links never land, and a file you changed meanwhile becomes a conflict for you to decide.")
                .font(Theme.Fonts.caption)
                .foregroundStyle(Theme.fg3)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Spacer()
                Button("Cancel", action: onCancel)
                    .buttonStyle(WorkspaceButtonStyle(small: false))
                    .keyboardShortcut(.cancelAction)
                Button(action: onLand) { Label("Land Changes", systemImage: "touchid") }
                    .buttonStyle(WorkspaceButtonStyle(kind: .accent, small: false))
                    .disabled(review.diff.truncated || review.diff.changes.isEmpty)
            }
        }
        .padding(Theme.Spacing.l)
        .frame(minWidth: 600, minHeight: 480)
        .onAppear { selected = selected ?? review.diff.changes.first?.key }
    }

    @ViewBuilder private var diffPane: some View {
        let change = review.diff.changes.first { $0.key == selected } ?? review.diff.changes.first
        ScrollView {
            if let change, let diff = change.diff {
                let lines = diff.split(separator: "\n", omittingEmptySubsequences: false)
                let isExpanded = expandedDiff == change.key
                VStack(alignment: .leading, spacing: 8) {
                    Text(verbatim: ApprovalDisplayText.visible(isExpanded ? diff : lines.prefix(Self.maxDiffLines).joined(separator: "\n")))
                        .font(Theme.Fonts.monoTimer)
                        .foregroundStyle(Theme.fg1)
                        .textSelection(.enabled)
                    if lines.count > Self.maxDiffLines {
                        Button(isExpanded ? "Show fewer lines" : "Show \(lines.count - Self.maxDiffLines) more lines") {
                            expandedDiff = isExpanded ? nil : change.key
                        }
                        .buttonStyle(WorkspaceButtonStyle(small: true))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text(verbatim: change?.note ?? "Pick a file to see its changes.")
                    .font(Theme.Fonts.caption)
                    .foregroundStyle(Theme.fg2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(8)
        .background(Theme.insetFill, in: RoundedRectangle(cornerRadius: Theme.Radius.field))
    }
}

#if DEBUG
private let previewReview = LandReview(
    groupID: "bestof-00112233445566778899aabbccddeeff", runID: "run-a", label: "A · Direct",
    task: "Fix the flaky test",
    diff: HeldDiff(changes: [
        HeldChange(root: "/Users/me/p", relative: "src/api.ts", kind: "changed",
                   diff: "--- a/src/api.ts\n+++ b/src/api.ts\n@@ -1 +1 @@\n-retry(1)\n+retry(3)\n", note: nil),
        HeldChange(root: "/Users/me/p", relative: "logo.png", kind: "added", diff: nil,
                   note: "binary or larger than 256 KB"),
    ], digest: "sha256:preview", truncated: false))

#Preview("BestOfLandSheet · Light") {
    BestOfLandSheet(review: previewReview, onLand: {}, onCancel: {}).redesignPreviewCanvas().preferredColorScheme(.light)
}
#Preview("BestOfLandSheet · Dark") {
    BestOfLandSheet(review: previewReview, onLand: {}, onCancel: {}).redesignPreviewCanvas().preferredColorScheme(.dark)
}
#Preview("BestOfLandSheet · Reduce Motion") {
    BestOfLandSheet(review: previewReview, onLand: {}, onCancel: {}).redesignPreviewCanvas()
        .preferredColorScheme(.light).forceReducedMotion()
}
#endif
