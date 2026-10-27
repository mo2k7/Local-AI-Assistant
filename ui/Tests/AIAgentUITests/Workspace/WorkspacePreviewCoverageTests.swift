import Foundation
import Testing

/// Redesign rule 10: every view previews in light, dark and Reduce Motion.
@Suite("Workspace preview coverage")
struct WorkspacePreviewCoverageTests {
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    @Test func everyWorkspaceViewPreviewsInAllThreeModes() throws {
        let views = Self.root.appendingPathComponent("AIAgentUI/Workspace/Views")
        let previews = try String(contentsOf: views.appendingPathComponent("WorkspacePreviews.swift"), encoding: .utf8)
        var missing: [String] = []
        for name in try FileManager.default.contentsOfDirectory(atPath: views.path) where name.hasSuffix(".swift") {
            let text = try String(contentsOf: views.appendingPathComponent(name), encoding: .utf8)
            let regex = try NSRegularExpression(pattern: #"(?m)^struct (\w+)(?:<[^>]*>)?: View(?:[,\s{])"#)
            for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                let view = (text as NSString).substring(with: match.range(at: 1))
                for mode in ["Light", "Dark", "Reduce Motion"] where !previews.contains("\"\(view) · \(mode)\"") {
                    missing.append("\(view) · \(mode)")
                }
            }
        }
        #expect(missing.isEmpty, "\(missing)")
    }
}
