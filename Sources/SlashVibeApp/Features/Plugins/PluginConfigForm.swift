import SlashVibeDomain
import SwiftUI

/// The configuration form declared by a plugin: shared by the "Settings" tab in plugin management and the speech recognition plugin selected in Settings › Voice;
/// both write the same managed config (`DevicePluginCoordinator.setConfigValue`).
/// Field titles are the plugin author's copy and are not localized.
struct PluginConfigForm: View {
    let plugin: DevicePluginConfigInput
    /// Writes a single field to the managed file; returns whether it succeeded.
    let save: (String, DevicePluginConfigValue) async -> Bool

    /// Values (key) that are committed but not yet persisted: the control shows them first, and once persisted the read model takes over.
    @State private var pendingValues: [String: DevicePluginConfigValue] = [:]
    /// The most recent write failure: the failure notice stays until the next write succeeds. The form is rebuilt with the plugin (the caller changes view identity by plugin id),
    /// so it does not leak into other plugins.
    @State private var saveFailed = false
    /// A number field whose text is not a valid number: a hint under the row, and nothing is written.
    @State private var invalidNumberFields: Set<String> = []

    var body: some View {
        VStack(spacing: nightScaled(0)) {
            // The managed config cannot be read: what follows are default values and the original file is untouched; the next write will rewrite it.
            if plugin.configLoadFailed {
                Text(CreatorCopy.pluginsConfigLoadFailed)
                    .font(Typography.control()).foregroundStyle(Theme.Colors.error)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, Theme.Spacing.sm)
            }
            if plugin.fields.isEmpty {
                Text(AppCopy.pluginsNoSettings).font(Typography.control()).foregroundStyle(Theme.Colors.textMuted)
            } else {
                ForEach(plugin.fields, id: \.key) { field in
                    fieldRow(field)
                }
                if saveFailed {
                    Text(CreatorCopy.pluginsSaveFailed)
                        .font(Typography.caption()).foregroundStyle(Theme.Colors.error)
                        .padding(.top, Theme.Spacing.sm)
                }
            }
        }
    }

    /// The field's current value: committed-but-unpersisted values take precedence, so the control does not jump back to the old value in the gap before persistence.
    private func value(_ key: String) -> DevicePluginConfigValue? {
        pendingValues[key] ?? plugin.values[key]
    }

    private func fieldRow(_ field: DevicePluginConfigField) -> some View {
        let invalidNumber = invalidNumberFields.contains(field.key)
        return SVSettingsRow(title: field.title, hint: invalidNumber ? CreatorCopy.pluginsInvalidNumber : nil, hintBelow: true) {
            switch field.kind {
            case .string, .secret:
                // Text and secrets are saved as you type (see `SVSettingsTextField`); secrets are masked by default, viewable with the eye button, and clearing removes them.
                SVSettingsTextField(label: field.title, value: Self.stringValue(value(field.key)),
                                    isSecret: field.kind == .secret, width: 200) { committed in
                    commit(field, .string(committed))
                }
            case .number:
                SVSettingsTextField(label: field.title, value: Self.textNumber(value(field.key)) ?? "") { text in
                    commitNumber(text, field: field)
                }
            case .boolean:
                SVSwitch(isOn: Binding(get: { Self.boolValue(value(field.key)) },
                                       set: { commit(field, .boolean($0)) }),
                         label: field.title)
            case .choice(let options):
                SVSelect(options: options.map { SVSelect.Option(id: $0, title: $0) },
                         selection: Binding(get: { Self.stringValue(value(field.key)) },
                                            set: { commit(field, .string($0)) }),
                         width: 180, accessibilityTitle: field.title)
            }
        }
    }

    private func commitNumber(_ text: String, field: DevicePluginConfigField) {
        guard let number = Double(text) else {
            invalidNumberFields.insert(field.key)
            return
        }
        invalidNumberFields.remove(field.key)
        commit(field, .number(number))
    }

    /// The control shows the committed value first, and once persisted the read model takes over; when a write fails the same value is withdrawn and the control returns to the value in the file.
    private func commit(_ field: DevicePluginConfigField, _ value: DevicePluginConfigValue) {
        let key = field.key
        pendingValues[key] = value
        Task {
            saveFailed = !(await save(key, value))
            // Keep the newer committer when there is a newer commit in the meantime.
            if pendingValues[key] == value {
                pendingValues[key] = nil
            }
        }
    }

    private static func stringValue(_ value: DevicePluginConfigValue?) -> String {
        if case .string(let raw)? = value { return raw }
        return ""
    }

    private static func boolValue(_ value: DevicePluginConfigValue?) -> Bool {
        if case .boolean(let raw)? = value { return raw }
        return false
    }

    private static func textNumber(_ value: DevicePluginConfigValue?) -> String? {
        if case .number(let raw)? = value {
            return raw == raw.rounded() && abs(raw) < 1e15 ? String(Int64(raw)) : "\(raw)"
        }
        return nil
    }
}
