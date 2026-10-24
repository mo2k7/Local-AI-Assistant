//
//  ReceiptNotificationCard.swift
//  AIAgentUI
//
//  T10 · Task receipt 1b, notification placement (Receipt.anatomy.md `isCard`). A 360 pt
//  card: app line with close, outcome disc + "{title} · {outcome}" + the sentence, then
//  two equal buttons (the way forward or Undo All, and View Receipt).
//
//  Timing is presentation only: when everything is OK the card hides itself after 8 s,
//  and the countdown pauses while the pointer is over it. When something needs the
//  owner's attention it stays until dismissed. Hiding never answers or undoes anything.
//

import SwiftUI

struct ReceiptNotificationCard: View {
    static let width: CGFloat = 360

    @Bindable var model: ReceiptModel
    let actions: ReceiptActions
    @State private var hovering = false
    @State private var remaining: TimeInterval = ReceiptNotificationTiming.autoHideAfter
    @ReducedMotion private var reduceMotion

    var body: some View {
        let autoHides = ReceiptNotificationTiming.autoHides(model.receipt)
        VStack(alignment: .leading, spacing: 10) {
            card
            Text(ReceiptNotificationTiming.caption(autoHides: autoHides))
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Theme.fg2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 6)
        }
        .frame(width: Self.width)
        .onHover { hovering = $0 }
        .task(id: HideKey(autoHides: autoHides, hovering: hovering || model.isConfirmingUndoAll || model.isUndoing)) {
            await runHideTimer(autoHides: autoHides)
        }
    }

    private struct HideKey: Hashable { let autoHides: Bool; let hovering: Bool }

    /// Counts down only while the pointer is away; hovering pauses it where it is.
    private func runHideTimer(autoHides: Bool) async {
        guard autoHides, !hovering, !model.isConfirmingUndoAll, !model.isUndoing, let dismiss = actions.dismiss else { return }
        let started = Date()
        do {
            try await Task.sleep(for: .milliseconds(Int(remaining * 1000)))
        } catch {
            remaining = max(0, remaining - Date().timeIntervalSince(started))
            return
        }
        dismiss()
    }

    private var card: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.notification, style: .continuous)
        let style = model.style
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                ZStack {
                    RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Theme.accent)
                    Icon(.brain, size: 12).foregroundStyle(Theme.onFill)
                }
                .frame(width: 20, height: 20)
                .accessibilityHidden(true)
                Text("AI Agent")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Theme.fg2)
                Text("now")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Theme.fg3)
                Spacer(minLength: 0)
                if let dismiss = actions.dismiss {
                    Button(action: dismiss) {
                        Icon(.x, size: 10, weight: .semibold)
                            .foregroundStyle(Theme.fg2)
                            .frame(width: 20, height: 20)
                            .background(Circle().fill(Theme.fg1.opacity(0.08)))
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Dismiss")
                }
            }
            HStack(alignment: .top, spacing: 10) {
                ZStack {
                    Circle().fill(style.tone.tint(16))
                    Icon(style.icon, size: 15, weight: .semibold).foregroundStyle(style.tone)
                }
                .frame(width: 30, height: 30)
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 5) {
                    (Text("\(model.receipt.title) · ").foregroundStyle(Theme.fg1)
                        + Text(style.label).foregroundStyle(style.ink))
                        .font(.system(size: 13.5, weight: .semibold))
                    ReceiptSentence(model: model, size: 12.5, color: Theme.fg2, lineHeight: 1.4)
                }
                .accessibilityElement(children: .combine)
            }
            if model.isConfirmingUndoAll {
                ReceiptUndoConfirm(model: model)
                    .transition(.riseIn())
            } else {
                HStack(spacing: 8) {
                    primaryButton
                    if let openWindow = actions.openWindow {
                        ReceiptActionButton(title: "View Receipt", icon: .win, action: openWindow)
                    }
                }
            }
            if let flash = model.flash {
                ReceiptFlashLine(text: flash)
            }
        }
        .padding(EdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 12))
        .background {
            // linear-gradient(135deg, glass-highlight, clear 50%) over the blurred material.
            ZStack {
                shape.fill(.ultraThinMaterial)
                shape.fill(LinearGradient(stops: [.init(color: Theme.glassHighlight, location: 0),
                                                  .init(color: Theme.clear, location: 0.5)],
                                          startPoint: .topLeading, endPoint: .bottomTrailing))
            }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(Theme.glassStroke, lineWidth: Theme.Size.hairline))
        .themeShadow(.floating)
        .animation(Motion.resolved(Motion.rise, reduceMotion: reduceMotion), value: model.isConfirmingUndoAll)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Task finished: \(model.receipt.title), \(style.label)")
    }

    /// Undo All when everything succeeded; otherwise the way forward (Receipt.logic.md
    /// `cardPrimary`). Undo All stands in when no way forward is wired.
    @ViewBuilder private var primaryButton: some View {
        let outcome = model.receipt.outcome
        if outcome != .succeeded, let way = model.wayForward, actions.wayForward != nil {
            ReceiptActionButton(title: way.label, icon: way.icon) {
                model.perform(way, with: actions.wayForward)
            }
        } else if outcome != .undone {
            ReceiptActionButton(title: "Undo All", icon: .undo,
                                isEnabled: !model.undoable.isEmpty && !model.isUndoing,
                                help: model.undoable.isEmpty ? model.sharedCantUndoReason : nil) {
                model.isConfirmingUndoAll = true
            }
        }
    }
}
