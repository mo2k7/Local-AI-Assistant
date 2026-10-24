//
//  Toast.swift
//  AIAgentUI
//
//  Redesign (T00): bottom-center confirmation with optional Undo. Radius 10,
//  padding 8 8 8 14, gap 12, `input-bg`, 0.5 floating stroke, floating
//  shadow, 500 12.5 pt, 18 pt above the bottom edge. Hides after 5 s.
//
//  The 5 s hide is presentation only: it never answers, approves or undoes
//  anything. Undo runs only when the owner clicks it.
//

import SwiftUI

/// One toast to show. A new value (new `id`) restarts the 5 s hide.
struct ToastItem: Identifiable, Equatable {
    let id: UUID
    let text: String
    let undo: (@MainActor () -> Void)?

    init(id: UUID = UUID(), text: String, undo: (@MainActor () -> Void)? = nil) {
        self.id = id
        self.text = text
        self.undo = undo
    }

    static func == (lhs: ToastItem, rhs: ToastItem) -> Bool { lhs.id == rhs.id && lhs.text == rhs.text }
}

struct Toast: View {
    /// tasks/00-foundations.md: auto-hide 5 s.
    static let autoHideAfter: Duration = .seconds(5)
    static let bottomInset: CGFloat = 18

    let text: String
    var undo: (@MainActor () -> Void)?

    init(_ text: String, undo: (@MainActor () -> Void)? = nil) {
        self.text = text
        self.undo = undo
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.toast, style: .continuous)
        HStack(spacing: 12) {
            HStack(spacing: 12) {
                Icon(.check, size: 13, weight: .semibold)
                    .foregroundStyle(Theme.success)
                Text(text)
                    .font(Theme.Fonts.toast)
                    .foregroundStyle(Theme.fg1)
                    .lineLimit(1)
            }
            .accessibilityElement(children: .combine)
            if let undo {
                Button("Undo", action: undo)
                    .buttonStyle(SmallNeutralButtonStyle())
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .padding(.vertical, 8)
        .background(shape.fill(Theme.inputBackground))
        .overlay(shape.strokeBorder(Theme.depthFloatingStroke, lineWidth: Theme.Size.hairline))
        .themeShadow(.floating)
        .fixedSize()
    }
}

/// Small neutral button (height 24, padding 0 10, radius 6, fill `fg-1` 6%,
/// 0.5 hairline, 600 11.5 pt).
struct SmallNeutralButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.smallButton, style: .continuous)
        configuration.label
            .font(Theme.Fonts.buttonSmall)
            .foregroundStyle(Theme.fg1)
            .padding(.horizontal, 10)
            .frame(height: Theme.Size.smallButton)
            .background(shape.fill(configuration.isPressed ? Theme.neutralFillHover : Theme.neutralFillSmall))
            .overlay(shape.strokeBorder(Theme.glassStroke, lineWidth: Theme.Size.hairline))
            .contentShape(shape)
    }
}

private struct ToastHost: ViewModifier {
    @Binding var item: ToastItem?
    @ReducedMotion private var reduceMotion

    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            ZStack {
                if let item {
                    Toast(item.text, undo: item.undo.map { undo in
                        { @MainActor in
                            undo()
                            dismiss(item.id)
                        }
                    })
                    .id(item.id)
                    .transition(.riseIn())
                    .task(id: item.id) {
                        try? await Task.sleep(for: Toast.autoHideAfter)
                        guard !Task.isCancelled else { return }
                        dismiss(item.id)
                    }
                }
            }
            .padding(.bottom, Toast.bottomInset)
        }
    }

    @MainActor
    private func dismiss(_ id: UUID) {
        guard item?.id == id else { return }
        withAnimation(Motion.resolved(Motion.rise, reduceMotion: reduceMotion)) {
            item = nil
        }
    }
}

extension View {
    /// Shows `item` as a bottom-center toast that hides itself after 5 s.
    func toast(_ item: Binding<ToastItem?>) -> some View {
        modifier(ToastHost(item: item))
    }
}

#if DEBUG
private struct ToastPreview: View {
    @State private var item: ToastItem? = ToastItem(
        text: "Rule removed. Run git status --short will ask again.",
        undo: {}
    )

    var body: some View {
        VStack(spacing: Theme.Spacing.m) {
            Toast("Added ~/Movies as Read Only.")
            Button("Show Toast") {
                withAnimation(Motion.rise) {
                    item = ToastItem(text: "Shell reset to defaults.", undo: {})
                }
            }
            .buttonStyle(SmallNeutralButtonStyle())
        }
        .frame(width: 460, height: 260)
        .toast($item)
        .redesignPreviewCanvas()
    }
}

#Preview("Toast · Light") { ToastPreview().preferredColorScheme(.light) }
#Preview("Toast · Dark") { ToastPreview().preferredColorScheme(.dark) }
#Preview("Toast · Reduce Motion") { ToastPreview().forceReducedMotion() }
#endif
