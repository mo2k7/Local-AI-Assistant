//
//  NotesDrawerHandle.swift
//  AIAgentUI
//
//  Redesign T08: the tab on the floating panel's edge while the drawer is closed
//  (anatomy `showHandle`): width 34, padding 12 0, radius 10 on the outer side,
//  `input-bg`, 0.5 stroke without the panel-side edge, surface shadow; note icon,
//  vertical "Notes" (`600 11.5px`) and the count (`500 10.5px` SF Mono).
//

import SwiftUI

struct NotesDrawerHandle: View {
    enum Side: Sendable { case leading, trailing }

    let count: Int
    /// The side of the panel the handle sits on (the drawer opens that way).
    var side: Side = .leading
    let open: () -> Void

    static let width: CGFloat = 34

    var body: some View {
        let radius: CGFloat = 10
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: side == .leading ? radius : 0,
            bottomLeadingRadius: side == .leading ? radius : 0,
            bottomTrailingRadius: side == .trailing ? radius : 0,
            topTrailingRadius: side == .trailing ? radius : 0,
            style: .continuous
        )
        Button(action: open) {
            VStack(spacing: 8) {
                Icon(.note, size: 14, weight: .medium)
                NotesVerticalTextLayout {
                    Text("Notes")
                        .font(NotesDrawerStyle.handle)
                        .fixedSize()
                        .rotationEffect(.degrees(-90))
                }
                Text("\(count)")
                    .font(NotesDrawerStyle.handleCount)
                    .foregroundStyle(Theme.fg2)
            }
            .foregroundStyle(Theme.fg1)
            .padding(.vertical, 12)
            .frame(width: Self.width)
            .background(shape.fill(Theme.inputBackground))
            .overlay(HandleBorder(side: side, radius: radius)
                .stroke(Theme.glassStroke, lineWidth: Theme.Size.hairline))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .themeShadow(.surface)
        .help("Notes ⌘⌥N")
        .accessibilityLabel("Notes, \(count)")
        .accessibilityHint("Opens the notes drawer")
    }
}

/// The handle's 0.5 pt border on every side but the one against the panel.
private struct HandleBorder: Shape {
    let side: NotesDrawerHandle.Side
    let radius: CGFloat

    func path(in rect: CGRect) -> Path {
        let r = min(radius, rect.height / 2, rect.width)
        let inset = Theme.Size.hairline / 2
        let rect = rect.insetBy(dx: inset, dy: inset)
        var path = Path()
        switch side {
        case .leading:
            // Open on the trailing (panel) side.
            path.move(to: CGPoint(x: rect.maxX + inset, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.minX + r, y: rect.minY))
            path.addArc(center: CGPoint(x: rect.minX + r, y: rect.minY + r), radius: r,
                        startAngle: .degrees(-90), endAngle: .degrees(180), clockwise: true)
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - r))
            path.addArc(center: CGPoint(x: rect.minX + r, y: rect.maxY - r), radius: r,
                        startAngle: .degrees(180), endAngle: .degrees(90), clockwise: true)
            path.addLine(to: CGPoint(x: rect.maxX + inset, y: rect.maxY))
        case .trailing:
            path.move(to: CGPoint(x: rect.minX - inset, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX - r, y: rect.minY))
            path.addArc(center: CGPoint(x: rect.maxX - r, y: rect.minY + r), radius: r,
                        startAngle: .degrees(-90), endAngle: .degrees(0), clockwise: false)
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - r))
            path.addArc(center: CGPoint(x: rect.maxX - r, y: rect.maxY - r), radius: r,
                        startAngle: .degrees(0), endAngle: .degrees(90), clockwise: false)
            path.addLine(to: CGPoint(x: rect.minX - inset, y: rect.maxY))
        }
        return path
    }
}
