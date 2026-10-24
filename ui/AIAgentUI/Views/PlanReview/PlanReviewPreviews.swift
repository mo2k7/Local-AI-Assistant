//
//  PlanReviewPreviews.swift
//  AIAgentUI
//
//  Plan review 1b (redesign T04): every prototype state, in light, dark and Reduce Motion,
//  from `PlanReviewFixtures` (DEBUG only).
//

#if DEBUG
import SwiftUI

/// One fixture state at the prototype's 1100 × 720.
struct PlanReviewPreviewHost: View {
    let state: PlanReviewFixtures.State
    @StateObject private var model: PlanReviewModel

    init(_ state: PlanReviewFixtures.State) {
        self.state = state
        _model = StateObject(wrappedValue: PlanReviewFixtures.model(state))
    }

    var body: some View {
        PlanReviewView(model: model, showsWindowControls: true)
            .frame(width: PlanReviewMetrics.windowWidth, height: PlanReviewMetrics.windowHeight)
            .padding(24)
            .redesignPreviewCanvas()
    }
}

#Preview("Review · waiting for the agent") { PlanReviewPreviewHost(.waiting) }
#Preview("Review · waiting · dark") { PlanReviewPreviewHost(.waiting).preferredColorScheme(.dark) }
#Preview("Card pending · Approve on") { PlanReviewPreviewHost(.pending) }
#Preview("Card pending · dark") { PlanReviewPreviewHost(.pending).preferredColorScheme(.dark) }
#Preview("Card pending · Reduce Motion") { PlanReviewPreviewHost(.pending).forceReducedMotion() }
#Preview("Touch ID") { PlanReviewPreviewHost(.auth) }
#Preview("Touch ID · dark") { PlanReviewPreviewHost(.auth).preferredColorScheme(.dark) }
#Preview("Touch ID · Reduce Motion") { PlanReviewPreviewHost(.auth).forceReducedMotion() }
#Preview("Applying") { PlanReviewPreviewHost(.applying) }
#Preview("Applying · Reduce Motion") { PlanReviewPreviewHost(.applying).forceReducedMotion() }
#Preview("Applied") { PlanReviewPreviewHost(.done) }
#Preview("Applied · dark") { PlanReviewPreviewHost(.done).preferredColorScheme(.dark) }
#Preview("Not applied") { PlanReviewPreviewHost(.failed) }
#Preview("Cancelled") { PlanReviewPreviewHost(.declined) }
#Preview("Cancelled · dark") { PlanReviewPreviewHost(.declined).preferredColorScheme(.dark) }
#Preview("Tree") { PlanReviewPreviewHost(.tree) }
#Preview("Tree · dark") { PlanReviewPreviewHost(.tree).preferredColorScheme(.dark) }
#Preview("Trash filter") { PlanReviewPreviewHost(.trashFilter) }
#Preview("No match") { PlanReviewPreviewHost(.noMatch) }
#Preview("Medium risk") { PlanReviewPreviewHost(.medium) }
#Preview("Medium risk · dark") { PlanReviewPreviewHost(.medium).preferredColorScheme(.dark) }
#Preview("Card differs from proposal") { PlanReviewPreviewHost(.differs) }
#Preview("Why (R4 fixture only)") { PlanReviewPreviewHost(.why) }
#Preview("220 changes") { PlanReviewPreviewHost(.large) }
#Preview("220 changes · Tree") { PlanReviewPreviewHost(.largeTree) }
#endif
