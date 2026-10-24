//
//  Icon.swift
//  AIAgentUI
//
//  Redesign (T00): prototype icon keys → SF Symbols, exactly as mapped in
//  `foundations/icons.md`. SF Symbols only; no custom SVG, no emoji.
//

import SwiftUI

/// A prototype icon key (`ic(name, size, strokeWidth)` in the logic files).
enum IconKey: String, CaseIterable, Sendable {
    case alert
    case app
    case arrow
    case arrowDown
    case arrowRight
    case arrowUp
    case ban
    case bell
    case bolt
    case book
    case brain
    case cart
    case cheat
    case check
    case checkCircle
    case chevD
    case chevDown
    case chevL
    case chevLeft
    case chevR
    case chevRight
    case chevUp
    case circle
    case clipboard
    case clock
    case copy
    case cpu
    case doc
    case dot
    case down
    case ext
    case eye
    case fail
    case file
    case finder
    case finger
    case flash
    case folder
    case folderPlus
    case formula
    case fp
    case gear
    case globe
    case hand
    case history
    case hl
    case info
    case key
    case left
    case link
    case list
    case lock
    case mic
    case minus
    case more
    case move
    case music
    case noUndo
    case note
    case octagon
    case ok
    case open
    case paperclip
    case pause
    case pencil
    case pin
    case play
    case plus
    case pointer
    case points
    case receipt
    case refresh
    case `repeat`
    case rerun
    case reset
    case retry
    case right
    case ring
    case screen
    case search
    case send
    case share
    case shield
    case shuffle
    case side
    case sliders
    case spark
    case stop
    case study
    case summary
    case sun
    case table
    case term
    case terminal
    case timeline
    case trash
    case tree
    case undo
    case up
    case warn
    case win
    case x

    /// The SF Symbol for this key (`foundations/icons.md`).
    var systemName: String {
        switch self {
        case .alert, .warn: return "exclamationmark.triangle"
        case .app: return "app"
        case .arrow, .arrowRight, .right: return "arrow.right"
        case .arrowDown: return "arrow.down"
        case .arrowUp, .send, .up: return "arrow.up"
        case .ban: return "nosign"
        case .bell: return "bell"
        case .bolt: return "bolt"
        case .book: return "book"
        case .brain: return "brain"
        case .cart: return "cart"
        case .cheat: return "doc.text.magnifyingglass"
        case .check: return "checkmark"
        case .checkCircle, .ok: return "checkmark.circle"
        case .chevD, .chevDown, .down: return "chevron.down"
        case .chevL, .chevLeft: return "chevron.left"
        case .chevR, .chevRight: return "chevron.right"
        case .chevUp: return "chevron.up"
        case .circle: return "circle"
        case .clipboard: return "list.bullet.clipboard"
        case .clock: return "clock"
        case .copy: return "doc.on.doc"
        case .cpu: return "cpu"
        case .doc: return "doc.text"
        case .dot: return "circle.fill"
        case .ext: return "arrow.up.right"
        case .eye: return "eye"
        case .fail: return "xmark.octagon"
        case .file: return "doc"
        case .finder, .win: return "macwindow"
        case .finger, .fp: return "touchid"
        case .flash: return "bolt.fill"
        case .folder: return "folder"
        case .folderPlus: return "folder.badge.plus"
        case .formula: return "function"
        case .gear: return "gearshape"
        case .globe: return "globe"
        case .hand: return "hand.raised"
        case .history: return "clock.arrow.circlepath"
        case .hl: return "highlighter"
        case .info: return "info.circle"
        case .key: return "key"
        case .left: return "arrow.left"
        case .link: return "link"
        case .list: return "list.bullet"
        case .lock: return "lock"
        case .mic: return "mic"
        case .minus: return "minus.circle"
        case .more: return "ellipsis"
        case .move: return "arrow.right.doc.on.clipboard"
        case .music: return "music.note"
        case .noUndo: return "arrow.uturn.backward.circle.badge.ellipsis"
        case .note: return "note.text"
        case .octagon: return "xmark.octagon.fill"
        case .open: return "arrow.up.forward.app"
        case .paperclip: return "paperclip"
        case .pause: return "pause"
        case .pencil: return "pencil"
        case .pin: return "pin"
        case .play: return "play"
        case .plus: return "plus"
        case .pointer: return "cursorarrow"
        case .points: return "list.number"
        case .receipt: return "doc.plaintext"
        case .refresh, .rerun: return "arrow.clockwise"
        case .repeat: return "repeat"
        case .reset: return "arrow.counterclockwise"
        case .retry: return "arrow.triangle.2.circlepath"
        case .ring: return "circle.dashed"
        case .screen: return "display"
        case .search: return "magnifyingglass"
        case .share: return "square.and.arrow.up"
        case .shield: return "lock.shield"
        case .shuffle: return "shuffle"
        case .side: return "sidebar.right"
        case .sliders: return "slider.horizontal.3"
        case .spark: return "sparkles"
        case .stop: return "stop.fill"
        case .study: return "graduationcap"
        case .summary: return "text.alignleft"
        case .sun: return "sun.max"
        case .table: return "tablecells"
        case .term, .terminal: return "terminal"
        case .timeline: return "list.bullet.below.rectangle"
        case .trash: return "trash"
        case .tree: return "list.bullet.indent"
        case .undo: return "arrow.uturn.backward"
        case .x: return "xmark"
        }
    }

    /// Weight rule (icons.md): `.semibold` at 12 pt and below (CAPS bands,
    /// small buttons), `.medium` above.
    static func defaultWeight(forSize size: CGFloat) -> Font.Weight {
        size <= 12 ? .semibold : .medium
    }
}

/// An SF Symbol drawn from a prototype key at the prototype's point size.
/// Decorative by default (hidden from accessibility); the control it sits in
/// carries the label.
struct Icon: View {
    let key: IconKey
    var size: CGFloat
    var weight: Font.Weight?

    init(_ key: IconKey, size: CGFloat = 13, weight: Font.Weight? = nil) {
        self.key = key
        self.size = size
        self.weight = weight
    }

    /// From a raw prototype key (e.g. `ApprovalRequest.icon`). An unknown key
    /// draws a plain circle rather than nothing.
    init(named rawKey: String, size: CGFloat = 13, weight: Font.Weight? = nil) {
        self.init(IconKey(rawValue: rawKey) ?? .circle, size: size, weight: weight)
    }

    var body: some View {
        Image(systemName: key.systemName)
            .font(.system(size: size, weight: weight ?? IconKey.defaultWeight(forSize: size)))
            .accessibilityHidden(true)
    }
}

#if DEBUG
private struct IconGallery: View {
    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(64), spacing: 6), count: 8), spacing: 10) {
            ForEach(IconKey.allCases, id: \.self) { key in
                VStack(spacing: 4) {
                    Icon(key, size: 16)
                        .foregroundStyle(Theme.fg1)
                    Text(verbatim: key.rawValue)
                        .font(Theme.Fonts.caption)
                        .foregroundStyle(Theme.fg2)
                        .lineLimit(1)
                }
            }
        }
        .padding(Theme.Spacing.l)
        .redesignPreviewCanvas()
    }
}

#Preview("Icons · Light") { IconGallery().preferredColorScheme(.light) }
#Preview("Icons · Dark") { IconGallery().preferredColorScheme(.dark) }
#Preview("Icons · Reduce Motion") { IconGallery().forceReducedMotion() }
#endif
