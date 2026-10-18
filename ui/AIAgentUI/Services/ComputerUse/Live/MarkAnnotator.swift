#if os(macOS)
import CoreGraphics
import CoreText
import Foundation

/// Draws set-of-marks badges ("#12") onto a screenshot so the model can name
/// elements by id instead of guessing coordinates.
///
/// - Element frames are screen points, top-left origin of the primary display
///   (C5); `scale` is image pixels per point.
/// - Each badge sits at the element's top-left corner, clamped inside the image.
///   Elements entirely off the image get no badge.
/// - Secure elements (C7) get a badge, and their whole frame is first covered
///   with one flat color, so neither the bullets (which reveal the length) nor
///   any revealed text ever reaches the model. Nothing else about a secure
///   element is drawn.
enum MarkAnnotator {
    /// Badge fill, the agent purple (#8b5cf6).
    static let badgeColor = CGColor(srgbRed: 0x8B / 255, green: 0x5C / 255, blue: 0xF6 / 255, alpha: 1)
    /// Redaction over secure fields.
    static let redactColor = CGColor(srgbRed: 0.55, green: 0.55, blue: 0.58, alpha: 1)
    static let fontSizePt: CGFloat = 10

    /// `redact`: extra frames (screen points) to cover, e.g. secure fields the
    /// element map did not list.
    ///
    /// Fails closed: returns nil (never the original, possibly unredacted,
    /// image) when it cannot draw.
    static func annotate(image: CGImage, elements: [LiveElement], scale: CGFloat, redact: [CGRect] = []) -> CGImage? {
        let w = image.width, h = image.height
        guard w > 0, h > 0, scale > 0,
              let ctx = CGContext(
                  data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: w, height: h)
        ctx.draw(image, in: bounds)

        // Work in top-left-origin pixel space.
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)

        let font = CTFontCreateWithName("Helvetica-Bold" as CFString, badgeFontPixels(scale: scale), nil)
        let pad = 2 * max(scale, 1)
        let badgeHeight = ceil(CTFontGetAscent(font) + CTFontGetDescent(font) + 2 * pad)

        // Redactions first, so no badge is painted over by a later redaction.
        let covered = elements.filter(\.secure).map { pixelRect($0, scale: scale) }
            + redact.map { CGRect(x: $0.minX * scale, y: $0.minY * scale, width: $0.width * scale, height: $0.height * scale) }
        for rect in covered {
            // Outset by 2 px so no anti-aliased sliver of the field survives.
            let r = rect.insetBy(dx: -2, dy: -2).intersection(bounds)
            guard !r.isNull, r.width > 0, r.height > 0 else { continue }
            ctx.setFillColor(redactColor)
            ctx.fill(r)
        }

        for el in elements {
            let r = pixelRect(el, scale: scale)
            guard r.width > 0, r.height > 0, r.intersects(bounds) else { continue }
            let line = CTLineCreateWithAttributedString(NSAttributedString(
                string: "#\(el.id)",
                attributes: [
                    NSAttributedString.Key(kCTFontAttributeName as String): font,
                    NSAttributedString.Key(kCTForegroundColorAttributeName as String):
                        CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1),
                ]
            ))
            let textWidth = ceil(CTLineGetTypographicBounds(line, nil, nil, nil))
            var badge = CGRect(x: r.minX, y: r.minY, width: textWidth + 2 * pad, height: badgeHeight)
            badge.origin.x = min(max(0, badge.minX), CGFloat(w) - badge.width)
            badge.origin.y = min(max(0, badge.minY), CGFloat(h) - badge.height)

            ctx.setFillColor(badgeColor)
            ctx.fill(badge)
            // CoreText draws with a bottom-left origin: flip locally for the glyphs.
            ctx.saveGState()
            ctx.translateBy(x: badge.minX + pad, y: badge.maxY - pad - CTFontGetDescent(font))
            ctx.scaleBy(x: 1, y: -1)
            ctx.textPosition = .zero
            CTLineDraw(line, ctx)
            ctx.restoreGState()
        }
        return ctx.makeImage()
    }

    /// Badge text size in image pixels: 10 pt, never below 11 px (legible
    /// for the model on a downscaled capture).
    static func badgeFontPixels(scale: CGFloat) -> CGFloat {
        max(minFontPixels, fontSizePt * scale)
    }
    static let minFontPixels: CGFloat = 11

    /// The element's frame in top-left-origin image pixels.
    static func pixelRect(_ el: LiveElement, scale: CGFloat) -> CGRect {
        let f = el.frameRect
        guard !f.isNull else { return .zero }
        return CGRect(x: f.minX * scale, y: f.minY * scale, width: f.width * scale, height: f.height * scale)
    }
}
#endif
