//
//  PlanReviewView.swift
//  AIAgentUI
//
//  Plan review 1b "Folders, list and inspector" (redesign T04): the full window.
//  Header (title, Plan Mode steps, List/Tree, filter) · filter chips · banner ·
//  Destinations sidebar | change list or Before/After trees | inspector · footer (risk,
//  revise field, Cancel Plan and Approve, equal weight) · sheets.
//
//  Keys: Esc = Cancel Plan (denies the pending card), Return does nothing, no button takes
//  keyboard focus (CONFLICTS C19). ↑/↓ move through the list.
//

import SwiftUI

/// The window T13 presents from "Review Plan" (1100 × 720 ideal).
struct PlanReviewWindow: View {
    static let allowsDecisions = false
    @ObservedObject var model: PlanReviewModel

    var body: some View {
        PlanReviewView(model: model, allowsDecisions: Self.allowsDecisions)
            .frame(minWidth: PlanReviewMetrics.minWidth, idealWidth: PlanReviewMetrics.windowWidth,
                   minHeight: PlanReviewMetrics.minHeight, idealHeight: PlanReviewMetrics.windowHeight)
    }
}

struct PlanReviewView: View {
    @ObservedObject var model: PlanReviewModel
    /// Draws the prototype's three window dots (previews and renders). The app window has
    /// the system's own; the space is kept either way.
    var showsWindowControls = false
    var allowsDecisions = true

    @ReducedMotion private var reduceMotion

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                PlanReviewHeader(model: model, showsWindowControls: showsWindowControls)
                PlanReviewHairline()
                PlanReviewFilterBar(model: model)
                PlanReviewHairline()
                if let banner = model.banner {
                    PlanReviewBannerView(banner: banner) { model.dismissBanner() }
                        .transition(.riseIn())
                    PlanReviewHairline()
                }
                HStack(spacing: 0) {
                    PlanReviewSidebar(model: model)
                        .frame(width: PlanReviewMetrics.sidebarWidth)
                    PlanReviewHairline(vertical: true)
                    PlanReviewMiddle(model: model)
                        .frame(maxWidth: .infinity)
                    PlanReviewHairline(vertical: true)
                    PlanReviewInspector(model: model)
                        .frame(width: PlanReviewMetrics.inspectorWidth)
                }
                .frame(maxHeight: .infinity)
                PlanReviewHairline()
                if allowsDecisions {
                    PlanReviewFooter(model: model)
                } else {
                    HStack(spacing: 12) {
                        Label("Review details here. Approvals stay in the task timeline.", systemImage: "info.circle")
                            .font(Theme.Fonts.body)
                            .foregroundStyle(Theme.fg2)
                        Spacer()
                        Button("Back to Task") {
                            model.onClose?()
                            #if os(macOS)
                            if DesktopTaskPresentation.shared.surface == .workspace {
                                AgentWindowController.shared.bringForward()
                            } else {
                                FloatingPanelController.shared.show()
                            }
                            #endif
                        }
                    }
                    .padding(14)
                }
            }
            // The scrim's `backdrop-filter: blur(3px)` (anatomy:524): the window behind a sheet
            // is unreadable, so only the sheet speaks.
            .blur(radius: model.sheet == nil ? 0 : PlanReviewMetrics.sheetScrimBlur)
            if let sheet = model.sheet {
                PlanReviewSheetOverlay(model: model, sheet: sheet)
                    .transition(.opacity)
                    .zIndex(1)
            }
        }
        .font(Theme.Fonts.body)
        .foregroundStyle(Theme.fg1)
        .background(Theme.panelBackground)
        .animation(Motion.resolved(Motion.rise, reduceMotion: reduceMotion), value: model.banner)
        .animation(Motion.resolved(Motion.reducedFade, reduceMotion: reduceMotion), value: model.sheet)
        .onAppear { model.loadDiskInfo() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(PlanReviewCopy.title(taskTitle: model.taskTitle, count: model.plan.count))
    }
}

// MARK: - Header

private struct PlanReviewHeader: View {
    @ObservedObject var model: PlanReviewModel
    var showsWindowControls: Bool
    @Environment(\.planReviewStaticLayout) private var staticLayout

    var body: some View {
        HStack(spacing: 12) {
            windowControls
            VStack(alignment: .leading, spacing: 2) {
                Text(PlanReviewCopy.title(taskTitle: model.taskTitle, count: model.plan.count))
                    .font(PlanReviewMetrics.Fonts.title)
                    .lineLimit(1)
                TimelineView(.everyMinute) { _ in
                    Text(PlanReviewCopy.subtitle(proposedAt: model.proposal.proposedAt, now: model.currentDate))
                        .font(PlanReviewMetrics.Fonts.subtitle)
                        .foregroundStyle(Theme.fg2)
                        .lineLimit(1)
                }
            }
            .layoutPriority(1)
            steps
                .padding(.leading, 2)
            Spacer(minLength: 0)
            viewToggle
            filterField
        }
        .padding(.horizontal, 14)
        .frame(height: PlanReviewMetrics.headerHeight)
    }

    @ViewBuilder private var windowControls: some View {
        if showsWindowControls {
            HStack(spacing: 8) {
                ForEach([0xFF5F57, 0xFEBC2E, 0x28C840], id: \.self) { hex in
                    Circle()
                        .fill(ThemeRGBA(hex: UInt32(hex)).color)
                        .overlay(Circle().strokeBorder(PlanReviewMetrics.windowControlRing, lineWidth: 0.5))
                        .frame(width: 12, height: 12)
                }
            }
            .accessibilityHidden(true)
        } else {
            Color.clear.frame(width: PlanReviewMetrics.windowControlsWidth, height: 12)
                .accessibilityHidden(true)
        }
    }

    private var steps: some View {
        let current = model.currentStep
        return HStack(spacing: 2) {
            ForEach(Array(PlanReviewCopy.steps.enumerated()), id: \.offset) { index, label in
                HStack(spacing: 4) {
                    PlanReviewPill(
                        icon: index < current ? .check : nil, iconSize: 10, text: label,
                        background: index == current ? Theme.accent.tint(13) : .clear,
                        foreground: index == current ? PlanReviewColors.accentInk
                            : index < current ? Theme.fg2 : Theme.fg3,
                        font: PlanReviewMetrics.Fonts.step, horizontalPadding: 7)
                    if index < PlanReviewCopy.steps.count - 1 {
                        Rectangle().fill(Theme.glassStroke).frame(width: 6, height: 1)
                    }
                }
            }
        }
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Plan steps")
        .accessibilityValue(PlanReviewCopy.steps.indices.contains(current)
                            ? "Step \(current + 1) of 5, \(PlanReviewCopy.steps[current])" : "All steps done")
    }

    private var viewToggle: some View {
        HStack(spacing: 2) {
            ForEach(PlanReviewModel.ViewMode.allCases, id: \.self) { mode in
                let on = model.viewMode == mode
                Button {
                    model.viewMode = mode
                } label: {
                    HStack(spacing: 5) {
                        Icon(mode == .list ? .list : .tree, size: 12)
                        Text(mode == .list ? PlanReviewCopy.list : PlanReviewCopy.tree)
                    }
                    .font(PlanReviewMetrics.Fonts.segment)
                    .foregroundStyle(on ? Theme.fg1 : Theme.fg2)
                    .padding(.horizontal, 10)
                    .frame(height: 24)
                    .background {
                        if on {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Theme.inputBackground)
                                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(Theme.glassStroke, lineWidth: Theme.Size.hairline))
                                .themeShadow(PlanReviewMetrics.segmentShadow)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.neutralFillSmall))
        .fixedSize()
    }

    private var filterField: some View {
        HStack(spacing: 6) {
            Icon(.search, size: 12, weight: .semibold)
                .foregroundStyle(Theme.fg2)
            if staticLayout {
                Text(model.query.isEmpty ? PlanReviewCopy.filterPlaceholder : model.query)
                    .foregroundStyle(model.query.isEmpty ? Theme.fg3 : Theme.fg1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                TextField("", text: $model.query, prompt: Text(PlanReviewCopy.filterPlaceholder)
                    .foregroundStyle(Theme.fg3))
                    .textFieldStyle(.plain)
            }
        }
        .font(PlanReviewMetrics.Fonts.field)
        .lineLimit(1)
        .padding(.horizontal, 8)
        .frame(minWidth: 110, maxWidth: 170)
        .frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.neutralFillSmall))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
            .strokeBorder(Theme.glassStroke, lineWidth: Theme.Size.hairline))
        .accessibilityLabel(PlanReviewCopy.filterPlaceholder)
    }
}

// MARK: - Filter bar

private struct PlanReviewFilterBar: View {
    @ObservedObject var model: PlanReviewModel

    var body: some View {
        HStack(spacing: 6) {
            ForEach(model.chips, id: \.self) { filter in
                chip(filter)
            }
            Spacer(minLength: 8)
            Text(model.viewMode == .tree ? PlanReviewCopy.treeHint : PlanReviewCopy.listHint)
                .font(PlanReviewMetrics.Fonts.hint)
                .foregroundStyle(Theme.fg2)
                .lineLimit(1)
        }
        .padding(.horizontal, 14)
        .frame(height: PlanReviewMetrics.filterBarHeight)
    }

    private func chip(_ filter: PlanReviewModel.Filter) -> some View {
        let on = model.filter == filter
        let tone: Color
        let icon: IconKey
        switch filter {
        case .all: tone = Theme.fg2; icon = .list
        case .move: tone = Theme.fg2; icon = .arrowRight
        case .rename: tone = Theme.accent; icon = .pencil
        case .copy: tone = PlanReviewColors.info; icon = .copy
        case .trash: tone = Theme.danger; icon = .trash
        }
        return Button {
            model.filter = filter
        } label: {
            HStack(spacing: 6) {
                Icon(icon, size: 11, weight: .semibold)
                    .foregroundStyle(tone.ink)
                Text(PlanReviewCopy.chip(filter))
                    .font(PlanReviewMetrics.Fonts.chip)
                    .foregroundStyle(Theme.fg1)
                Text("\(model.count(for: filter))")
                    .font(PlanReviewMetrics.Fonts.chipCount)
                    .foregroundStyle(Theme.fg2)
            }
            .padding(.leading, 8)
            .padding(.trailing, 9)
            .frame(height: 24)
            .background(Capsule().fill(on ? Theme.accent.tint(12) : .clear))
            .overlay(Capsule().strokeBorder(on ? Theme.accent.tint(40) : Theme.glassStroke,
                                            lineWidth: Theme.Size.hairline))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityLabel("\(PlanReviewCopy.chip(filter)), \(model.count(for: filter))")
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

// MARK: - Banner

private struct PlanReviewBannerView: View {
    var banner: PlanReviewModel.Banner
    var onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 9) {
            Icon(banner == .waitingForAgent ? .info : .alert, size: 13)
                .foregroundStyle(Theme.fg2)
            Text(PlanReviewCopy.banner(banner))
                .font(PlanReviewMetrics.Fonts.banner)
                .lineSpacing(2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            Button(action: onDismiss) {
                Icon(.x, size: 10, weight: .semibold)
                    .foregroundStyle(Theme.fg2)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(PlanReviewCopy.dismiss)
            .accessibilityLabel(PlanReviewCopy.dismiss)
        }
        .padding(.vertical, 6)
        .padding(.leading, 14)
        .padding(.trailing, 10)
        .frame(minHeight: 36)
        .background(Theme.fg1.opacity(0.04))
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Footer

private struct PlanReviewFooter: View {
    @ObservedObject var model: PlanReviewModel

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                PlanReviewPill(
                    icon: model.isHighRisk ? .alert : .move, text: model.riskLabel,
                    background: model.isHighRisk ? Theme.danger.tint(13) : Theme.warning.tint(15),
                    foreground: model.isHighRisk ? PlanReviewColors.dangerInk : PlanReviewColors.warningInk)
                    .accessibilityLabel(model.riskLabel)
                Text(model.riskText)
                    .font(PlanReviewMetrics.Fonts.riskText)
                    .foregroundStyle(Theme.fg2)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .help(model.riskText)
                Text(model.selectionSummary)
                    .font(PlanReviewMetrics.Fonts.selSummary)
                    .lineLimit(1)
                    .fixedSize()
            }
            HStack(spacing: 8) {
                reviseField
                EqualButtonRow(
                    [
                        .init(id: "plan.cancel", title: PlanReviewCopy.cancelPlan, icon: .x, role: .deny,
                              help: PlanReviewCopy.cancelHelp) { model.cancel() },
                        .init(id: "plan.approve", title: model.approveLabel,
                              icon: model.approveNeedsOwnerAuth ? .finger : .check,
                              isEnabled: model.canApprove, help: model.approveHelp) { model.approve() },
                    ],
                    height: PlanReviewMetrics.footerButtonHeight,
                    cornerRadius: PlanReviewMetrics.footerButtonRadius,
                    font: PlanReviewMetrics.Fonts.footerButton,
                    spacing: PlanReviewMetrics.footerButtonGap,
                    allowsKeyboardActivation: false,
                    escapeTriggersDeny: model.sheet == nil
                )
                .frame(width: PlanReviewMetrics.footerButtonWidth * 2 + PlanReviewMetrics.footerButtonGap)
                .accessibilityIdentifier("plan.buttons")
            }
        }
        .padding(.top, 9)
        .padding(.horizontal, 14)
        .padding(.bottom, 12)
    }

    /// "Revise in words" has no IPC (R4): drawn, disabled, and says why.
    /// STUB(T04): revise the plan in words — BACKEND.md R4 (`prompt.plan_ref` intent "revise").
    private var reviseField: some View {
        HStack(spacing: 8) {
            Icon(.brain, size: 13)
                .foregroundStyle(Theme.fg2)
            Text(PlanReviewCopy.revisePlaceholder)
                .font(PlanReviewMetrics.Fonts.revise)
                .foregroundStyle(Theme.fg3)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            ZStack {
                Circle().fill(Theme.fg1.opacity(0.08))
                Icon(.arrowUp, size: 12, weight: .semibold)
                    .foregroundStyle(Theme.fg3)
            }
            .frame(width: 26, height: 26)
            .help(PlanReviewCopy.sendToAgent)
        }
        .padding(.leading, 10)
        .padding(.trailing, 4)
        .frame(height: 34)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.inputBackground))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
            .strokeBorder(Theme.glassStroke, lineWidth: 1))
        .help(PlanReviewCopy.reviseUnavailable)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(PlanReviewCopy.revisePlaceholder)
        .accessibilityValue("Unavailable")
        .accessibilityHint(PlanReviewCopy.reviseUnavailable)
    }
}
