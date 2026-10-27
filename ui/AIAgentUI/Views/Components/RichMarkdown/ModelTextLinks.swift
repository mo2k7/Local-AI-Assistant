//
//  ModelTextLinks.swift
//  AIAgentUI
//
//  Links in model-written answers. The model is an untrusted principal, so only a web page may
//  be one click away: a `file:` or app-scheme link (`x-apple.systempreferences:`, `aiagent:` …)
//  would open a file or launch an app, which only a carded shell `open` may do (CLAUDE.md secure
//  defaults). Other links keep their words and lose the click, as notes and the document
//  viewer already do.
//

import Foundation
import SwiftUI

enum ModelTextLinks {
    nonisolated static let clickableSchemes: Set<String> = ["http", "https"]

    nonisolated static func isClickable(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), clickableSchemes.contains(scheme),
              let host = url.host, !host.isEmpty else { return false }
        return true
    }

    /// `value` with every link that isn't clickable removed (its text stays).
    nonisolated static func sanitized(_ value: AttributedString) -> AttributedString {
        var value = value
        for run in value.runs {
            if let link = run.link, !isClickable(link) { value[run.range].link = nil }
        }
        return value
    }

    /// For a view showing model text: allowed links go to the surrounding handler (so the
    /// app's own routing stays), anything else is dropped. A second line behind `sanitized`.
    static func guardAction(_ outer: OpenURLAction) -> OpenURLAction {
        OpenURLAction { url in
            guard isClickable(url) else { return .discarded }
            outer(url)
            return .handled
        }
    }
}
