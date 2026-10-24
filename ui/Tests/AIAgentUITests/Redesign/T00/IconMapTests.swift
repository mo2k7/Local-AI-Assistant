import Foundation
import Testing
@testable import AIAgentApp
#if canImport(AppKit)
import AppKit
#endif

/// foundations/icons.md: every prototype key maps to a real SF Symbol.
@Suite("T00 · Icon map")
struct IconMapTests {
    /// The table in foundations/icons.md has 102 keys.
    @Test("Every icons.md key exists, nothing extra")
    func keyCount() {
        #expect(IconKey.allCases.count == 102)
        #expect(Set(IconKey.allCases.map(\.rawValue)).count == 102)
    }

    @Test("Key set and symbols match foundations/icons.md")
    func matchesSpecTable() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // T00
            .deletingLastPathComponent()   // Redesign
            .deletingLastPathComponent()   // AIAgentUITests
            .deletingLastPathComponent()   // Tests
            .deletingLastPathComponent()   // ui
            .deletingLastPathComponent()   // repo root
            .appendingPathComponent("foundations/icons.md")
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            return   // the spec file isn't shipped with every checkout
        }
        let regex = try NSRegularExpression(pattern: #"^\| `(\w+)` \| `([\w.]+)` \|"#, options: .anchorsMatchLines)
        let range = NSRange(text.startIndex..., in: text)
        var spec: [String: String] = [:]
        for match in regex.matches(in: text, range: range) {
            let key = String(text[Range(match.range(at: 1), in: text)!])
            let symbol = String(text[Range(match.range(at: 2), in: text)!])
            spec[key] = symbol
        }
        #expect(spec.count == 102)
        #expect(Set(spec.keys) == Set(IconKey.allCases.map(\.rawValue)))
        for key in IconKey.allCases {
            #expect(key.systemName == spec[key.rawValue], "\(key.rawValue)")
        }
    }

    @Test("Spot checks from icons.md")
    func spotChecks() {
        #expect(IconKey.finger.systemName == "touchid")
        #expect(IconKey.fp.systemName == "touchid")
        #expect(IconKey.shield.systemName == "lock.shield")
        #expect(IconKey.alert.systemName == "exclamationmark.triangle")
        #expect(IconKey.octagon.systemName == "xmark.octagon.fill")
        #expect(IconKey.stop.systemName == "stop.fill")
        #expect(IconKey.dot.systemName == "circle.fill")
        #expect(IconKey.repeat.systemName == "repeat")
        #expect(IconKey.noUndo.systemName == "arrow.uturn.backward.circle.badge.ellipsis")
    }

    @Test("Filled symbols only where icons.md allows (dot, stop, octagon, flash)")
    func filledOnlyWhereAllowed() {
        let filled = IconKey.allCases.filter { $0.systemName.hasSuffix(".fill") }
        #expect(Set(filled) == [.dot, .stop, .octagon, .flash])
    }

    @Test("Weight rule: semibold at 12 pt and below, medium above")
    func weights() {
        #expect(IconKey.defaultWeight(forSize: 10) == .semibold)
        #expect(IconKey.defaultWeight(forSize: 12) == .semibold)
        #expect(IconKey.defaultWeight(forSize: 13) == .medium)
        #expect(IconKey.defaultWeight(forSize: 24) == .medium)
    }

    @Test("Unknown raw keys fall back to a plain circle")
    func unknownKey() {
        #expect(Icon(named: "nope").key == .circle)
        #expect(Icon(named: "trash").key == .trash)
    }

    #if canImport(AppKit)
    @Test("Every mapped SF Symbol exists on this macOS")
    func symbolsExist() {
        for key in IconKey.allCases {
            #expect(NSImage(systemSymbolName: key.systemName, accessibilityDescription: nil) != nil,
                    "\(key.rawValue) → \(key.systemName)")
        }
    }
    #endif
}
