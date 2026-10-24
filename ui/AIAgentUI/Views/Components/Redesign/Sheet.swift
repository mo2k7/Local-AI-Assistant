//
//  Sheet.swift
//  AIAgentUI
//
//  Redesign (T00): the small confirm sheet (Touch ID, delete). Width 320,
//  padding 20 18 16, radius 14, `input-bg` + blur, 0.5 floating stroke,
//  floating shadow, centered column gap 10. Icon disc 48 (tone @14%), title
//  700 14, body 500 12 `fg-2`, two equal 30 pt buttons (gap 8, 6 above),
//  optional footnote 500 11 `fg-3`.
//
//  Decision row rules hold: no default button, Return does nothing, Esc =
//  Cancel. A Touch ID sheet's confirm should call `TouchIDGateModel.perform`.
//

import SwiftUI

struct Sheet: View {
    struct Action {
        let title: String
        var icon: IconKey?
        let action: @MainActor () -> Void

        init(_ title: String, icon: IconKey? = nil, action: @escaping @MainActor () -> Void) {
            self.title = title
            self.icon = icon
            self.action = action
        }
    }

    static let width: CGFloat = 320

    let icon: IconKey
    var tone: Color
    let title: String
    let message: String
    var footnote: String?
    let cancel: Action
    let confirm: Action

    init(
        icon: IconKey,
        tone: Color,
        title: String,
        body: String,
        footnote: String? = nil,
        cancel: Action,
        confirm: Action
    ) {
        self.icon = icon
        self.tone = tone
        self.title = title
        self.message = body
        self.footnote = footnote
        self.cancel = cancel
        self.confirm = confirm
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.sheet, style: .continuous)
        VStack(spacing: 10) {
            ZStack {
                Circle().fill(tone.tint(14))
                Icon(icon, size: 24, weight: .regular)
                    .foregroundStyle(tone)
            }
            .frame(width: 48, height: 48)
            .accessibilityHidden(true)
            Text(title)
                .font(Theme.Fonts.sheetTitle)
                .foregroundStyle(Theme.fg1)
                .accessibilityAddTraits(.isHeader)
            Text(message)
                .font(Theme.Fonts.secondaryBody)
                .foregroundStyle(Theme.fg2)
                .fixedSize(horizontal: false, vertical: true)
            EqualButtonRow([
                .init(id: "cancel", title: cancel.title, icon: cancel.icon, role: .deny, action: cancel.action),
                .init(id: "confirm", title: confirm.title, icon: confirm.icon, action: confirm.action),
            ], height: Theme.Size.sheetButton, font: Theme.Fonts.buttonLarge, spacing: 8)
            .padding(.top, 6)
            if let footnote {
                Text(footnote)
                    .font(Theme.Fonts.footnote)
                    .foregroundStyle(Theme.fg3)
            }
        }
        .multilineTextAlignment(.center)
        .padding(EdgeInsets(top: 20, leading: 18, bottom: 16, trailing: 18))
        .frame(width: Self.width)
        .background {
            ZStack {
                shape.fill(.ultraThinMaterial)
                shape.fill(Theme.inputBackground)
            }
        }
        .overlay(shape.strokeBorder(Theme.depthFloatingStroke, lineWidth: Theme.Size.hairline))
        .themeShadow(.floating)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
    }
}

private struct SheetHost<SheetContent: View>: ViewModifier {
    let isPresented: Bool
    @ViewBuilder let sheet: () -> SheetContent

    func body(content: Content) -> some View {
        content.overlay {
            ZStack(alignment: .top) {
                if isPresented {
                    // Scrim rgba(0,0,0,.18), 150 ms fade; sheet 70 pt from the top, pop in.
                    Theme.scrim
                        .ignoresSafeArea()
                        .contentShape(Rectangle())
                        .transition(.opacity.animation(Motion.reducedFade))
                    sheet()
                        .padding(.top, 70)
                        .transition(.popIn())
                }
            }
        }
    }
}

extension View {
    /// Presents `sheet` centered over this view with the prototype's scrim.
    /// Tapping the scrim does nothing (a decision needs a button).
    func redesignSheet<SheetContent: View>(
        isPresented: Bool,
        @ViewBuilder sheet: @escaping () -> SheetContent
    ) -> some View {
        modifier(SheetHost(isPresented: isPresented, sheet: sheet))
    }
}

#if DEBUG
private struct SheetPreview: View {
    var body: some View {
        Color.clear
            .frame(width: 520, height: 380)
            .redesignSheet(isPresented: true) {
                Sheet(
                    icon: .fp,
                    tone: Theme.danger,
                    title: "Touch ID Required",
                    body: "Change “Run with sudo” in Shell from Never to Ask First. AI Agent will still ask with Touch ID each time.",
                    footnote: "Or press Touch ID on your keyboard",
                    cancel: .init("Cancel") {},
                    confirm: .init("Use Touch ID", icon: .fp) {}
                )
            }
            .redesignPreviewCanvas()
    }
}

private struct DeleteSheetPreview: View {
    var body: some View {
        Sheet(
            icon: .trash,
            tone: Theme.warning,
            title: "Delete All History?",
            body: "This removes 214 sessions and their receipts from this Mac. Undo stops working for past tasks. Notes are kept.",
            cancel: .init("Cancel") {},
            confirm: .init("Delete History") {}
        )
        .padding(40)
        .redesignPreviewCanvas()
    }
}

#Preview("Sheet · Light") { SheetPreview().preferredColorScheme(.light) }
#Preview("Sheet · Dark") { SheetPreview().preferredColorScheme(.dark) }
#Preview("Sheet · Reduce Motion") { SheetPreview().forceReducedMotion() }
#Preview("Sheet · Delete · Light") { DeleteSheetPreview().preferredColorScheme(.light) }
#Preview("Sheet · Delete · Dark") { DeleteSheetPreview().preferredColorScheme(.dark) }
#endif
