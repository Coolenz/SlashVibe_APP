import SwiftUI

/// The only dropdown select (`.st-sel`): fixed width 208 in a settings row (aligned within the same card), the same height as the buttons in the row, the current value is checked, and an "Add" action can be placed last;
/// the filter bar of transcription records passes `height`, and the sort control uses `isBare`. The dropdown of the key-mapping table on the keys page needs right-side annotations and keyboard navigation; see `KeymapMenuPanel` separately.
struct SVSelect: View {
    struct Option: Hashable { let id: String; let title: String; var icon: String? = nil }
    let options: [Option]
    @Binding var selection: String
    var addTitle: String? = nil
    var onAdd: () -> Void = {}
    /// Inline value (design spec `.st-row .v` + arrow): gray text, no frame, used for rows like plugin settings that change only one value.
    var isPlain = false
    /// Design spec width of dropdowns and inputs in a settings row.
    static let rowWidth: CGFloat = 208
    /// Design spec width; option text that overflows is truncated and does not widen the control.
    var width: CGFloat = SVSelect.rowWidth
    /// Design spec height; when nil, takes the height of the in-row button (a frameless `isBare` follows the text). The filter bar of transcription records uses 44.
    var height: CGFloat? = nil
    /// Sort control of design spec Records (`.rc-ctl` transparent background): only text and an arrow, no background color or border.
    var isBare = false
    /// Screen reader title; the current value is written in accessibilityValue.
    var accessibilityTitle: String? = nil
    /// When true, fills the width given from outside (a filter bar laid out by column width), ignoring `width`.
    var fillsWidth = false

    var body: some View {
        SVMenuButton(accessibilityLabel: accessibilityTitle ?? "", minWidth: isBare || isPlain ? 180 : width,
                       edge: isBare ? .trailing : .leading, sections: { menuSections }) {
            if isPlain {
                HStack(spacing: Theme.Spacing.md) {
                    Text(options.first(where: { $0.id == selection })?.title ?? "—").lineLimit(1)
                    SVIcon(asset: "V2ChevronDown", size: nightScaled(14))
                }
                .font(Typography.body())
                .foregroundStyle(Theme.Colors.textMuted)
                .contentShape(Rectangle())
            } else {
            HStack(spacing: Theme.Spacing.sm) {
                if let icon = options.first(where: { $0.id == selection })?.icon {
                    SVIcon(asset: icon, size: nightScaled(14)).foregroundStyle(Theme.Colors.inkSecondaryStrong)
                }
                Text(options.first(where: { $0.id == selection })?.title ?? "—").lineLimit(1)
                Spacer(minLength: nightScaled(8))
                SVIcon(asset: "V2ChevronDown", size: nightScaled(14)).foregroundStyle(Theme.Colors.textMuted)
            }
            .font(Typography.control())
            .foregroundStyle(Theme.Colors.textPrimary)
            .padding(.leading, Theme.Spacing.md).padding(.trailing, Theme.Spacing.sm).padding(.vertical, Theme.Spacing.xs)
            .frame(width: fillsWidth ? nil : nightScaled(width), height: resolvedHeight.map(nightScaled))
            .frame(maxWidth: fillsWidth ? .infinity : nil)
            .background(isBare ? Color.clear : Theme.Colors.nightControl, in: RoundedRectangle(cornerRadius: Theme.Radius.small))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.small).stroke(isBare ? Color.clear : Theme.Colors.nightBorder, lineWidth: 1))
            .contentShape(Rectangle())
            }
        }
        .fixedSize(horizontal: !fillsWidth, vertical: true)
        .accessibilityValue(options.first(where: { $0.id == selection })?.title ?? "")
    }

    private var resolvedHeight: CGFloat? {
        height ?? (isBare ? nil : SVButtonStyle.height(.row))
    }

    private var menuSections: [SVMenuSection] {
        var sections = [SVMenuSection(items: options.map { option in
            SVMenuItem(title: option.title, icon: option.icon.map { .asset($0) },
                         isSelected: option.id == selection) { selection = option.id }
        })]
        if let addTitle {
            sections.append(SVMenuSection(items: [SVMenuItem(title: addTitle, icon: .asset("V2Plus"), action: onAdd)]))
        }
        return sections
    }
}


extension SVSelect {
    /// Use when option values are not strings: `values` is (value, display text). When the current value is not among the options, shows "—".
    init<Value: Hashable>(values: [(Value, String)], selection: Binding<Value>, width: CGFloat = SVSelect.rowWidth,
                          height: CGFloat? = nil, isBare: Bool = false, accessibilityTitle: String? = nil,
                          fillsWidth: Bool = false) {
        self.init(
            options: values.indices.map { Option(id: String($0), title: values[$0].1) },
            selection: Binding(
                get: { values.firstIndex { $0.0 == selection.wrappedValue }.map(String.init) ?? "" },
                set: { id in
                    if let index = Int(id), values.indices.contains(index) { selection.wrappedValue = values[index].0 }
                }),
            width: width, height: height, isBare: isBare, accessibilityTitle: accessibilityTitle, fillsWidth: fillsWidth)
    }
}
