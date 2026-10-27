import Foundation
import Testing
@testable import AIAgentApp
#if canImport(AppKit)
import AppKit
#endif

// T13-QA · the shared rules that are about what the redesign views are made of (rule 10 and
// the brief's "colours through Theme, icons through Icon/IconKey"). These are source scans over
// the redesign's view files, because no runtime API exposes "which colour literal drew this".

enum QASource {
    static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()   // QA
        .deletingLastPathComponent()   // Redesign
        .deletingLastPathComponent()   // AIAgentUITests
        .deletingLastPathComponent()   // Tests
        .deletingLastPathComponent()   // ui
        .deletingLastPathComponent()   // repo root

    static func read(_ relative: String) throws -> String {
        try String(contentsOf: repoRoot.appendingPathComponent(relative), encoding: .utf8)
    }

    /// Folders that are entirely redesign code.
    static let redesignFolders = [
        "Components/Redesign", "Composer", "ComputerUse/Live", "History", "Notes", "Palette",
        "PlanReview", "Receipt", "Timeline", "Background",
        // Session 4: the Workspaces → Runs window (outside Views/).
        "../Workspace", "../Workspace/Model", "../Workspace/Views",
    ]

    /// Redesign files that live next to legacy code.
    static let redesignFiles = [
        "Approval/ApprovalCard.swift", "Approval/ApprovalCardView.swift", "Approval/ApprovalCardPreviews.swift",
        "Approval/ApprovalCardModel.swift",
        "DocumentViewer/DocCitationParser.swift", "DocumentViewer/DocPDFPane.swift",
        "DocumentViewer/DocViewerFixtures.swift", "DocumentViewer/DocViewerModels.swift",
        "DocumentViewer/DocViewerStyle.swift", "DocumentViewer/DocumentChatOverlay.swift",
        "DocumentViewer/DocumentChatSession.swift", "DocumentViewer/DocumentViewerModal.swift",
        "DocumentViewer/DocumentViewerPreviews.swift",
        "Onboarding/OnboardingModel.swift", "Onboarding/OnboardingPreviews.swift",
        "Onboarding/OnboardingServices.swift", "Onboarding/OnboardingView.swift", "Onboarding/SetupRows.swift",
        "Settings/FoldersPane.swift", "Settings/GeneralSettingsPane.swift", "Settings/ModelSettingsPane.swift",
        "Settings/PrivacySettingsPane.swift", "Settings/SettingsChrome.swift", "Settings/SettingsDeepLink.swift",
        "Settings/SettingsWindowView.swift", "Settings/ToolPermissionsModel.swift",
        "Settings/ToolPermissionsPane.swift", "Settings/WithoutAskingPane.swift",
        "Shell/TerminalCommandBlock.swift", "Shell/TerminalPanelActions.swift", "Shell/TerminalPanelModel.swift",
        "Shell/TerminalPanelPreviews.swift", "Shell/TerminalPanelView.swift",
    ]

    /// (path relative to `ui/AIAgentUI/Views`, text) for every redesign view file.
    static func redesignViews() throws -> [(path: String, text: String)] {
        let views = repoRoot.appendingPathComponent("ui/AIAgentUI/Views")
        var paths: [String] = []
        for folder in redesignFolders {
            let names = try FileManager.default.contentsOfDirectory(atPath: views.appendingPathComponent(folder).path)
            paths += names.filter { $0.hasSuffix(".swift") }.sorted().map { "\(folder)/\($0)" }
        }
        paths += redesignFiles
        return try paths.map { path in
            (path, try String(contentsOf: views.appendingPathComponent(path), encoding: .utf8))
        }
    }

    /// Code lines with whole-line comments dropped and trailing `//` comments cut (only on
    /// lines without string literals, so a "//" inside a string is kept).
    static func codeLines(_ text: String) -> [(number: Int, code: String)] {
        text.components(separatedBy: "\n").enumerated().compactMap { index, line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("//") || trimmed.hasPrefix("///") || trimmed.hasPrefix("*") { return nil }
            var code = line
            if !line.contains("\""), let range = line.range(of: "//") { code = String(line[..<range.lowerBound]) }
            return (index + 1, code)
        }
    }

    static func matches(_ pattern: String, in text: String) throws -> [(path: Int, line: String)] {
        let regex = try NSRegularExpression(pattern: pattern)
        return codeLines(text).flatMap { number, code in
            regex.matches(in: code, range: NSRange(code.startIndex..., in: code)).map { _ in (number, code) }
        }
    }
}

@Suite("T13-QA · redesign views: emoji, symbols, colours, keys")
struct QASourceRulesTests {
    @Test func theScanSeesTheRedesign() throws {
        let files = try QASource.redesignViews()
        #expect(files.count >= 90)
        #expect(files.allSatisfy { !$0.text.isEmpty })
    }

    // MARK: Rule 10: no emoji

    @Test func noEmojiInUIStrings() throws {
        var hits: [String] = []
        for file in try QASource.redesignViews() {
            for (number, code) in QASource.codeLines(file.text) {
                for scalar in code.unicodeScalars where scalar.value >= 0x2000 {
                    let p = scalar.properties
                    if p.isEmojiPresentation || scalar.value == 0xFE0F || (0x1F000...0x1FAFF).contains(scalar.value) {
                        hits.append("\(file.path):\(number) U+\(String(scalar.value, radix: 16, uppercase: true))")
                    }
                }
            }
        }
        #expect(hits.isEmpty, "\(hits)")
    }

    // MARK: Rule 10: SF Symbols only

    #if canImport(AppKit)
    @Test func everyIconKeyIsARealSFSymbol() {
        let missing = IconKey.allCases.filter { NSImage(systemSymbolName: $0.systemName, accessibilityDescription: nil) == nil }
        #expect(missing.isEmpty, "\(missing)")
    }

    @Test func literalSymbolNamesAreRealSFSymbols() throws {
        var missing: [String] = []
        let regex = try NSRegularExpression(pattern: #"systemName:\s*"([A-Za-z0-9.]+)""#)
        for file in try QASource.redesignViews() {
            for (number, code) in QASource.codeLines(file.text) {
                for match in regex.matches(in: code, range: NSRange(code.startIndex..., in: code)) {
                    let name = String(code[Range(match.range(at: 1), in: code)!])
                    if NSImage(systemSymbolName: name, accessibilityDescription: nil) == nil {
                        missing.append("\(file.path):\(number) \(name)")
                    }
                }
            }
        }
        #expect(missing.isEmpty, "\(missing)")
    }
    #endif

    @Test func noAssetOrBitmapIcons() throws {
        // Image(nsImage:) is allowed only for document content (PDF pages and thumbnails).
        let allowedBitmap: Set<String> = ["DocumentViewer/DocumentViewerModal.swift"]
        var hits: [String] = []
        for file in try QASource.redesignViews() {
            for hit in try QASource.matches(#"Image\(\s*"|NSImage\(named:|Image\(decorative:\s*""#, in: file.text) {
                hits.append("\(file.path):\(hit.path)")
            }
            if !allowedBitmap.contains(file.path) {
                for hit in try QASource.matches(#"Image\(nsImage:"#, in: file.text) {
                    hits.append("\(file.path):\(hit.path)")
                }
            }
        }
        #expect(hits.isEmpty, "\(hits)")
    }

    // MARK: Colours only through Theme

    /// Literal colours found by T13-QA on `redesign/main` (cf8b15c). Each one is routed in
    /// handoff/requests/T13-QA.md (Q-colour). This is a ratchet: a file may go down, never up,
    /// and a file not listed here may have none.
    /// Every redesign view is at zero literal colours (fix lanes A–D, Theme.onFill): no exceptions.
    static let literalColourBaseline: [String: Int] = [:]

    static let literalColourPattern: String = {
        let named = "(white|black|red|blue|green|orange|yellow|purple|pink|gray|grey|cyan|mint|teal|indigo|brown|primaryBlue|textSecondary|textPrimary)"
        return [
            #"Color\(\s*(red|white|hue|\.sRGB|hex|#|nsColor:\s*\.system)"#,
            #"NSColor\(\s*(red|white|calibrated|srgb|deviceRed|named|hue)"#,
            #"NSColor\.system[A-Z]"#,
            #"Color\."# + named + #"\b"#,
            #"(foregroundStyle|foregroundColor|fill|stroke|strokeBorder|background|tint|shadow\(color:)\(\s*\."# + named + #"\b"#,
            #"[\[\s(,]\."# + named + #"\.opacity\("#,
        ].map { "(?:\($0))" }.joined(separator: "|")
    }()

    @Test func noNewLiteralColoursOutsideTheme() throws {
        var regressions: [String] = []
        var counts: [String: Int] = [:]
        for file in try QASource.redesignViews() {
            let hits = try QASource.matches(Self.literalColourPattern, in: file.text)
            if !hits.isEmpty { counts[file.path] = hits.count }
            let allowed = Self.literalColourBaseline[file.path] ?? 0
            if hits.count > allowed {
                regressions.append("\(file.path): \(hits.count) literal colours (allowed \(allowed)): "
                                   + hits.map { "\($0.path)" }.joined(separator: ","))
            }
        }
        #expect(regressions.isEmpty, "\(regressions)")
        // Keep the baseline honest: report (don't fail) when a file got cleaner.
        let improved = Self.literalColourBaseline.filter { (counts[$0.key] ?? 0) < $0.value }
        if !improved.isEmpty {
            print("T13-QA: lower the literal-colour baseline for \(improved.keys.sorted())")
        }
    }

    // MARK: Rule 1: no default button anywhere in the redesign

    @Test func noDefaultButtonOrReturnShortcut() throws {
        var hits: [String] = []
        for file in try QASource.redesignViews() {
            for hit in try QASource.matches(#"keyboardShortcut\(\s*\.defaultAction|keyboardShortcut\(\s*\.return|keyboardShortcut\(\s*KeyEquivalent\.return|keyboardShortcut\(\s*"\\r""#, in: file.text) {
                hits.append("\(file.path):\(hit.path)")
            }
        }
        #expect(hits.isEmpty, "\(hits)")
    }

    /// Decision rows never opt into keyboard activation (C19). The only rows that do are
    /// non-decision rows: the Without Asking rule editor (Remove Rule · Done) and the setup
    /// window's Back · Next navigation.
    @Test func onlyNonDecisionRowsOptIntoKeyboardActivation() throws {
        let nonDecision: Set<String> = ["Settings/WithoutAskingPane.swift", "Onboarding/OnboardingView.swift"]
        var hits: [String] = []
        for file in try QASource.redesignViews() where !nonDecision.contains(file.path) {
            for hit in try QASource.matches(#"allowsKeyboardActivation:\s*true"#, in: file.text) {
                hits.append("\(file.path):\(hit.path)")
            }
        }
        #expect(hits.isEmpty, "\(hits)")
        let onboarding = try QASource.read("ui/AIAgentUI/Views/Onboarding/OnboardingView.swift")
        // The setup window's own approval demo row stays unfocusable.
        #expect(onboarding.contains("allowsKeyboardActivation: false, escapeTriggersDeny: false"))
    }

    @Test @MainActor func computerUseGuardButtonsAreNotFocusable() {
        #expect(!GuardCard.buttonsFocusable)
    }
}
