//
//  ModePicker.swift
//  AIAgentUI — Design System
//
//  Pixel-close port of the Direct/Plan/Teacher segmented mode picker from
//  `ui_kits/macos-panel/WelcomeView.jsx` lines 29-33 and 62-68.
//
//  Spec:
//    - Container: rgba(0,0,0,0.04) fill, 4pt inner padding, 10pt radius,
//      0.5pt stroke rgba(60,60,67,0.1).
//    - Each button: 6pt icon/text gap, padding 6pt vertical × 10pt horizontal,
//      7pt corner radius, caption font weight 600.
//    - Active: white fill, mode color text, shadow 0 1pt 2pt rgba(0,0,0,0.08).
//    - Inactive: transparent fill, fg-2 text.
//    - Mode icons: Direct=bolt.fill, Plan=list.bullet, Teacher=book.fill
//      (these replace our existing mode config iconNames for the welcome
//      screen so the visual matches the design bundle).
//

import SwiftUI

/// A single option in the `ModePicker`.
struct ModePickerOption: Identifiable, Hashable, Sendable {
    let id: String
    let label: String
    let iconName: String
    let color: Color

    static func == (lhs: ModePickerOption, rhs: ModePickerOption) -> Bool {
        lhs.id == rhs.id
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

extension ModePickerOption {
    /// Default set mirroring WelcomeView.jsx WELCOME_MODES.
    static let direct = ModePickerOption(
        id: "direct",
        label: "Direct",
        iconName: "bolt.fill",
        color: .primaryBlue
    )

    static let plan = ModePickerOption(
        id: "plan",
        label: "Plan",
        iconName: "list.bullet",
        color: .statusToolCall
    )

    static let teacher = ModePickerOption(
        id: "teacher",
        label: "Teacher",
        iconName: "book.fill",
        color: .statusStreaming
    )

    static let defaults: [ModePickerOption] = [.direct, .plan, .teacher]
}

/// Segmented Direct/Plan/Teacher picker. Mirrors the JSX `wvStyle.modes`
/// container + `modeBtn` style.
struct ModePicker: View {

    let options: [ModePickerOption]
    @Binding var selectedId: String
    var onChange: ((ModePickerOption) -> Void)? = nil

    init(
        options: [ModePickerOption] = ModePickerOption.defaults,
        selectedId: Binding<String>,
        onChange: ((ModePickerOption) -> Void)? = nil
    ) {
        self.options = options
        self._selectedId = selectedId
        self.onChange = onChange
    }

    var body: some View {
        HStack(spacing: 6) {
            ForEach(options) { option in
                let isActive = option.id == selectedId
                Button {
                    selectedId = option.id
                    onChange?(option)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: option.iconName)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(isActive ? option.color : .textSecondary)

                        Text(option.label)
                            .font(.caption.weight(.semibold))
                            .foregroundColor(isActive ? option.color : .textSecondary)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 7)
                            .fill(isActive ? Color.white : Color.clear)
                            .shadow(
                                color: isActive ? Color.black.opacity(0.08) : .clear,
                                radius: 2,
                                x: 0,
                                y: 1
                            )
                    )
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(option.label))
                .accessibilityAddTraits(isActive ? [.isSelected] : [])
            }
        }
        .padding(4)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(Color.black.opacity(0.04))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.glassStroke.opacity(0.35), lineWidth: 0.5)
        )
        .animation(.smooth(duration: 0.25), value: selectedId)
    }
}

// MARK: - Preview

#if DEBUG
private struct ModePickerPreview: View {
    @State private var selected = "direct"
    var body: some View {
        VStack(spacing: 12) {
            ModePicker(selectedId: $selected)
            Text("Selected: \(selected)")
                .font(.caption)
                .foregroundColor(.textSecondary)
        }
        .padding()
        .background(Color.panelBackground)
    }
}

struct ModePicker_Previews: PreviewProvider {
    static var previews: some View {
        ModePickerPreview()
    }
}
#endif
