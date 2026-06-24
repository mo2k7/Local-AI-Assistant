//
//  GrantAutoTuneAdminView.swift
//  AIAgentUI
//
//  Admin surface for `GrantUsageAnalyzer` recommendations.  Closes the
//  P2.6 follow-up noted in
//  `docs/superpowers/specs/2026-04-16-siri-intents-design.md` §A.2 P2.6.
//
//  The analyzer itself is pure analytics over the current
//  `GrantStore.shared.allPersistentGrants()` population.  This view
//  surfaces the recommendation to the user, explains the heuristics
//  (confidence + rationale), and offers a single "Apply" action that
//  writes the recommendation into `GrantCacheConfiguration.shared` so
//  the tuning actually lands somewhere persistent.
//
//  Spec reference: §A.2 P2.6 "analyzer + admin UI".
//

#if os(iOS)

import SwiftUI
import AIAgentCore

/// Settings → Privacy → Grant Cache Tuning.
///
/// Displays the current (tunable) expiry thresholds plus the analyzer's
/// recommendation.  The recommendation is recomputed on every
/// `.onAppear` so users coming back see fresh numbers if new grants
/// were created in the interim.
@available(iOS 17.0, *)
struct GrantAutoTuneAdminView: View {

    // MARK: - State

    /// Observable, persisted config object.  Changes here survive
    /// relaunch.
    @State private var config = GrantCacheConfiguration.shared

    /// The latest recommendation from `GrantUsageAnalyzer`.  `nil`
    /// before `.onAppear` has fired; thereafter always non-nil.
    @State private var recommendation: ExpiryRecommendation?

    /// Count of grants used to compute the recommendation.  Surfaced
    /// in the sub-header.
    @State private var grantCount: Int = 0

    /// Shown briefly after Apply / Reset so the user sees the action
    /// took effect.
    @State private var banner: String?

    // MARK: - Body

    var body: some View {
        List {
            currentConfigSection
            recommendationSection
            actionsSection
            lastAppliedSection
            explainerSection
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Grant Cache Tuning")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: refresh)
    }

    // MARK: - Sections

    private var currentConfigSection: some View {
        Section {
            HStack {
                Text("Max age")
                Spacer()
                Text("\(config.maxAgeDays) days")
                    .font(.body.monospaced())
                    .foregroundStyle(Color.textSecondary)
                    .accessibilityIdentifier("grantAutoTune.currentMaxAge")
            }
            HStack {
                Text("Use count ceiling")
                Spacer()
                Text("\(config.useCountCeiling)")
                    .font(.body.monospaced())
                    .foregroundStyle(Color.textSecondary)
                    .accessibilityIdentifier("grantAutoTune.currentCeiling")
            }
        } header: {
            Text("Current configuration")
        } footer: {
            Text("These thresholds control when persistent grants expire. A longer max age means fewer re-prompts; a lower use-count ceiling limits blast radius if a grant is compromised.")
                .font(.footnote)
        }
    }

    @ViewBuilder
    private var recommendationSection: some View {
        if let rec = recommendation {
            Section {
                HStack {
                    Text("Confidence")
                    Spacer()
                    ConfidenceBadge(confidence: rec.confidence)
                        .accessibilityIdentifier("grantAutoTune.confidenceBadge")
                }
                HStack {
                    Text("Suggested max age")
                    Spacer()
                    Text("\(rec.recommendedMaxAgeDays) days")
                        .font(.body.monospaced())
                        .foregroundStyle(
                            rec.recommendedMaxAgeDays == config.maxAgeDays
                                ? Color.textSecondary
                                : Color.primaryBlue
                        )
                }
                HStack {
                    Text("Suggested ceiling")
                    Spacer()
                    Text("\(rec.recommendedUseCountCeiling)")
                        .font(.body.monospaced())
                        .foregroundStyle(
                            rec.recommendedUseCountCeiling == config.useCountCeiling
                                ? Color.textSecondary
                                : Color.primaryBlue
                        )
                }

                VStack(alignment: .leading, spacing: ThemeConstants.spacingXS) {
                    Text("Rationale")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.textSecondary)
                        .textCase(.uppercase)
                        .tracking(0.4)
                    Text(rec.rationale)
                        .font(.footnote)
                        .foregroundStyle(Color.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, ThemeConstants.spacingXS)
            } header: {
                Text(recommendationHeader(for: rec))
            }
        } else {
            Section {
                HStack {
                    ProgressView()
                        .controlSize(.small)
                    Text("Computing recommendation…")
                        .font(.caption)
                        .foregroundStyle(Color.textSecondary)
                }
            }
        }
    }

    @ViewBuilder
    private var actionsSection: some View {
        if let rec = recommendation {
            Section {
                Button {
                    apply(rec)
                } label: {
                    HStack {
                        Image(systemName: "checkmark.seal.fill")
                        Text("Apply recommendation")
                    }
                }
                .disabled(applyIsNoop(rec))
                .accessibilityIdentifier("grantAutoTune.applyButton")

                Button(role: .destructive) {
                    reset()
                } label: {
                    HStack {
                        Image(systemName: "arrow.uturn.backward")
                        Text("Reset to defaults")
                    }
                }
                .disabled(config.appliedAt == nil
                    && config.maxAgeDays == GrantCacheConfiguration.defaultMaxAgeDays
                    && config.useCountCeiling == GrantCacheConfiguration.defaultUseCountCeiling)
                .accessibilityIdentifier("grantAutoTune.resetButton")
            } footer: {
                if let banner {
                    Label(banner, systemImage: "checkmark.circle.fill")
                        .font(.footnote)
                        .foregroundStyle(Color.success)
                }
            }
        }
    }

    private var lastAppliedSection: some View {
        Section {
            HStack {
                Text("Last applied")
                Spacer()
                Text(lastAppliedLabel)
                    .font(.body.monospaced())
                    .foregroundStyle(Color.textSecondary)
            }
            if let summary = config.appliedRecommendationSummary {
                VStack(alignment: .leading, spacing: ThemeConstants.spacingXS) {
                    Text("Previous rationale")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.textSecondary)
                        .textCase(.uppercase)
                        .tracking(0.4)
                    Text(summary)
                        .font(.caption)
                        .foregroundStyle(Color.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, ThemeConstants.spacingXS)
            }
        }
    }

    private var explainerSection: some View {
        Section {
            Text("Recommendations are derived from \(grantCount) persistent grant\(grantCount == 1 ? "" : "s") using heuristics from GrantUsageAnalyzer. Applying a recommendation is safe — you can always reset to defaults.")
                .font(.footnote)
                .foregroundStyle(Color.textSecondary)
        }
    }

    // MARK: - Actions

    private func refresh() {
        let grants = GrantStore.shared.allPersistentGrants()
        grantCount = grants.count
        recommendation = GrantUsageAnalyzer().recommend(grants: grants)
    }

    private func apply(_ rec: ExpiryRecommendation) {
        config.apply(rec)
        banner = "Applied."
        // Refresh recommendation against the new baseline so the
        // "Suggested == Current" comparison re-evaluates.
        refresh()
    }

    private func reset() {
        config.reset()
        banner = "Reset to defaults."
        refresh()
    }

    // MARK: - Helpers

    private func applyIsNoop(_ rec: ExpiryRecommendation) -> Bool {
        rec.recommendedMaxAgeDays == config.maxAgeDays
            && rec.recommendedUseCountCeiling == config.useCountCeiling
    }

    private func recommendationHeader(for rec: ExpiryRecommendation) -> String {
        let total = rec.basedOnStatistics.totalGrants
        return "Recommendation (based on \(total) grant\(total == 1 ? "" : "s"))"
    }

    // Hoisted to a single static instance — allocating a formatter per render
    // is wasteful. (L)
    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return formatter
    }()

    private var lastAppliedLabel: String {
        guard let date = config.appliedAt else { return "never" }
        return Self.relativeFormatter.localizedString(for: date, relativeTo: Date())
    }
}

// MARK: - Confidence badge

@available(iOS 17.0, *)
private struct ConfidenceBadge: View {
    let confidence: ExpiryRecommendation.Confidence

    var body: some View {
        Text(label)
            .font(.caption.weight(.semibold))
            .tracking(0.4)
            .padding(.horizontal, ThemeConstants.spacingS)
            .padding(.vertical, 3)
            .background(
                Capsule(style: .continuous)
                    .fill(color.opacity(0.15))
            )
            .overlay(
                Capsule(style: .continuous)
                    .stroke(color.opacity(0.3), lineWidth: 0.8)
            )
            .foregroundStyle(color)
    }

    private var label: String {
        switch confidence {
        case .low:    return "LOW"
        case .medium: return "MEDIUM"
        case .high:   return "HIGH"
        }
    }

    private var color: Color {
        switch confidence {
        case .low:    return .warning
        case .medium: return .primaryBlue
        case .high:   return .success
        }
    }
}

#endif
