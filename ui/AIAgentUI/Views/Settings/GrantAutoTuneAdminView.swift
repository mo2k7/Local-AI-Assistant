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
                    .font(.system(.body, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("grantAutoTune.currentMaxAge")
            }
            HStack {
                Text("Use count ceiling")
                Spacer()
                Text("\(config.useCountCeiling)")
                    .font(.system(.body, design: .monospaced))
                    .foregroundStyle(.secondary)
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
                        .font(.system(.body, design: .monospaced))
                        .foregroundStyle(
                            rec.recommendedMaxAgeDays == config.maxAgeDays
                                ? Color.secondary
                                : Color.blue
                        )
                }
                HStack {
                    Text("Suggested ceiling")
                    Spacer()
                    Text("\(rec.recommendedUseCountCeiling)")
                        .font(.system(.body, design: .monospaced))
                        .foregroundStyle(
                            rec.recommendedUseCountCeiling == config.useCountCeiling
                                ? Color.secondary
                                : Color.blue
                        )
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Rationale")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .textCase(.uppercase)
                    Text(rec.rationale)
                        .font(.system(size: 13))
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 4)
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
                        .foregroundStyle(.secondary)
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
                        .foregroundStyle(.green)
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
                    .font(.system(.body, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            if let summary = config.appliedRecommendationSummary {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Previous rationale")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .textCase(.uppercase)
                    Text(summary)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 4)
            }
        }
    }

    private var explainerSection: some View {
        Section {
            Text("Recommendations are derived from \(grantCount) persistent grant\(grantCount == 1 ? "" : "s") using heuristics from GrantUsageAnalyzer. Applying a recommendation is safe — you can always reset to defaults.")
                .font(.footnote)
                .foregroundStyle(.secondary)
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

    private var lastAppliedLabel: String {
        guard let date = config.appliedAt else { return "never" }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return formatter.localizedString(for: date, relativeTo: Date())
    }
}

// MARK: - Confidence badge

@available(iOS 17.0, *)
private struct ConfidenceBadge: View {
    let confidence: ExpiryRecommendation.Confidence

    var body: some View {
        Text(label)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(
                Capsule(style: .continuous)
                    .fill(color.opacity(0.15))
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
        case .low:    return .orange
        case .medium: return .blue
        case .high:   return .green
        }
    }
}

#endif
