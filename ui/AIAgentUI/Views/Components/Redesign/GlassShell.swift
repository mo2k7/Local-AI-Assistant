//
//  GlassShell.swift
//  AIAgentUI
//
//  Semantic surfaces under shared rule 9. Transient surfaces may use material;
//  native windows own their outer edge and shadow.
//

import SwiftUI

struct GlassShell<Content: View>: View {
    var radius: CGFloat
    var depth: GlassDepth
    @ViewBuilder var content: () -> Content

    init(radius: CGFloat = Theme.Radius.panel, depth: GlassDepth = .base, @ViewBuilder content: @escaping () -> Content) {
        self.radius = radius
        self.depth = depth
        self.content = content
    }

    var body: some View {
        content().glassShell(radius: radius, depth: depth)
    }
}

private struct GlassShellModifier: ViewModifier {
    let radius: CGFloat
    let depth: GlassDepth
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        #if os(macOS)
        content
            .background {
                if depth == .floating && !reduceTransparency {
                    shape.fill(.regularMaterial)
                } else {
                    shape.fill(Color(nsColor: depth == .base ? .windowBackgroundColor : .controlBackgroundColor))
                }
            }
            .clipShape(shape)
            .overlay {
                if contrast == .increased && depth != .base {
                    shape.strokeBorder(Theme.fg2, lineWidth: 1)
                }
            }
        #else
        content
            .background {
                ZStack {
                    shape.fill(depth.material)
                    shape.fill(LinearGradient(
                        stops: [
                            .init(color: Theme.glassHighlight, location: 0),
                            .init(color: Theme.clear, location: 0.5),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing))
                }
            }
            .clipShape(shape)
            .overlay(shape.strokeBorder(depth.stroke, lineWidth: Theme.Size.hairline))
            .themeShadow(depth)
        #endif
    }
}

extension View {
    /// Wraps the view in the redesign glass container.
    func glassShell(radius: CGFloat = Theme.Radius.panel, depth: GlassDepth = .base) -> some View {
        modifier(GlassShellModifier(radius: radius, depth: depth))
    }
}

#if DEBUG
private struct GlassShellPreview: View {
    var body: some View {
        GlassShell(radius: Theme.Radius.panel) {
            VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                Text("AI Agent")
                    .font(Theme.Fonts.panelTitle)
                    .foregroundStyle(Theme.fg1)
                GlassShell(radius: Theme.Radius.card, depth: .surface) {
                    Text("Card in timeline")
                        .font(Theme.Fonts.body)
                        .foregroundStyle(Theme.fg1)
                        .padding(Theme.Spacing.m)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                GlassShell(radius: Theme.Radius.popover, depth: .floating) {
                    Text("Popover")
                        .font(Theme.Fonts.secondaryBody)
                        .foregroundStyle(Theme.fg2)
                        .padding(Theme.Spacing.s)
                }
            }
            .padding(Theme.Spacing.l)
            .frame(width: 320, height: 240, alignment: .topLeading)
        }
        .padding(40)
        .redesignPreviewCanvas()
    }
}

#Preview("GlassShell · Light") { GlassShellPreview().preferredColorScheme(.light) }
#Preview("GlassShell · Dark") { GlassShellPreview().preferredColorScheme(.dark) }
#Preview("GlassShell · Reduce Motion") { GlassShellPreview().forceReducedMotion() }
#endif
