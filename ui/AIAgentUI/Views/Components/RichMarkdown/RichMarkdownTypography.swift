//
//  RichMarkdownTypography.swift
//  AIAgentUI
//
//  The type rich Markdown sets in (power features Session 1). Hosts pass theirs through the
//  environment: the chat bubble its answer type (size, face, line height, block rhythm and its
//  accented headings and list markers), so an answer with math reads exactly like one without.
//  Notes and documents keep the defaults. Formulas use the body size, so inline math matches
//  the words around it.
//

import SwiftUI

struct RichMarkdownTypography: Equatable {
    var bodySize: CGFloat = 13
    var design: Font.Design = .default
    /// Extra points between lines of one paragraph.
    var lineSpacing: CGFloat = 3
    /// Points between blocks; nil keeps the style's own.
    var blockSpacing: CGFloat?
    /// Points between list items.
    var itemSpacing: CGFloat = 5
    /// The chat's accent: a bar beside headings and tinted list markers.
    var accented = false

    var body: Font { .system(size: bodySize, weight: .regular, design: design) }

    func headingSize(_ level: Int) -> CGFloat {
        let scale: CGFloat = switch level { case 1: 1.38; case 2: 1.2; case 3: 1.08; default: 1 }
        return (bodySize * scale).rounded()
    }

    func heading(_ level: Int) -> Font {
        .system(size: headingSize(level), weight: .semibold, design: design)
    }

    /// Points a nested list item moves in per level.
    var indent: CGFloat { (bodySize * 1.4).rounded() }

    /// A list marker's column, so every item's text starts at the same place.
    var markerWidth: CGFloat { (bodySize * 1.6).rounded() }

    /// The widest a table cell grows before its text wraps.
    var maxCellWidth: CGFloat { (bodySize * 22).rounded() }
}

private struct RichMarkdownTypographyKey: EnvironmentKey {
    static let defaultValue = RichMarkdownTypography()
}

extension EnvironmentValues {
    var richMarkdownTypography: RichMarkdownTypography {
        get { self[RichMarkdownTypographyKey.self] }
        set { self[RichMarkdownTypographyKey.self] = newValue }
    }
}
