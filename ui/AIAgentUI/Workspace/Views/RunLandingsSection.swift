//
//  RunLandingsSection.swift
//  AIAgentUI
//
//  Session 4. What a run's VM edits landed in the owner's folders (Session 5's
//  `shell.landed`), in its inspector: Undo per landing and each conflict's choice, through
//  Session 5's `LandingUndoRow` / `ConflictCard` and `LandingStore`. A landing belongs to
//  the run whose prompt asked for it (`request_id` is `<run id>` or `<run id>.<n>`).
//

import SwiftUI

struct RunLandingsSection: View {
    let runID: RunID
    var store: LandingStore = .shared

    static func landings(for runID: RunID, in store: LandingStore) -> [LandingEvent] {
        store.landings { RunStore.runID(forRequest: $0.requestID) == runID }
    }

    var body: some View {
        let landings = Self.landings(for: runID, in: store)
        if !landings.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("CHANGES LANDED")
                    .font(Theme.Fonts.capsLabel)
                    .tracking(Theme.Fonts.capsTracking)
                    .foregroundStyle(Theme.fg3)
                ForEach(landings) { landing in
                    if !landing.landed.isEmpty || !landing.refused.isEmpty {
                        LandingUndoRow(event: landing) { try? await store.undo(landing) }
                    }
                    ForEach(landing.conflicts) { conflict in
                        ConflictCard(conflict: conflict) { keepYours in
                            try? await store.resolve(conflict, in: landing, keepYours: keepYours)
                        }
                    }
                }
            }
            .padding(.horizontal, Theme.Spacing.m)
            .padding(.vertical, Theme.Spacing.s)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Changes landed")
        }
    }
}
