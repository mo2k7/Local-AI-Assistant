//
//  RedesignPreviewSupport.swift
//  AIAgentUI
//
//  Redesign (T00): the desk background the prototypes draw behind windows.
//  Previews only (tokens.md §1: "not shipped").
//

#if DEBUG
import SwiftUI

private struct RedesignPreviewCanvas: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let palette = Theme.palette(for: colorScheme)
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(
                // linear-gradient(160deg, top, bottom)
                LinearGradient(
                    colors: [palette.deskTop.color, palette.deskBottom.color],
                    startPoint: UnitPoint(x: 0.33, y: 0),
                    endPoint: UnitPoint(x: 0.67, y: 1)
                )
            )
    }
}

extension View {
    /// Places a preview on the prototype's desk gradient for the current scheme.
    func redesignPreviewCanvas() -> some View {
        modifier(RedesignPreviewCanvas())
    }
}
#endif
