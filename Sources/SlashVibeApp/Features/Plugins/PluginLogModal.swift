import SlashVibeApplication
import SwiftUI

/// Plugin log overlay: renders the plugin output captured by the host in monospace (stderr in an error color); following the tail can be
/// paused (when scrolling back), and clearing only clears the buffer without affecting the process. The buffer is cleared when the host exits, with no cross-
/// launch history. The model is created by the page when opened and released when closed (the subscription is canceled with it).
struct PluginLogModal: View {
    @ObservedObject var model: PluginLogModel
    let onDismiss: () -> Void

    private static let bottomAnchor = "plugin-log-bottom"

    var body: some View {
        SVDialog(title: AppCopy.pluginsLogTitle(model.title), subtitle: AppCopy.pluginsLogSubtitle, width: .large,
                 onClose: onDismiss) {
            logArea
        } footer: {
            controls
        }
        .task { await model.load() }
    }

    // MARK: - Log area

    private var logArea: some View {
        Group {
            if model.lines.isEmpty {
                Text(CreatorCopy.pluginsLogEmpty)
                    .font(Typography.caption(.regular))
                    .foregroundStyle(Theme.Colors.textMuted)
                    .frame(maxWidth: .infinity, minHeight: 320, alignment: .center)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: true) {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(Array(model.lines.enumerated()), id: \.offset) { _, line in
                                Text(line.text)
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .foregroundStyle(line.isError ? Theme.Colors.error : Theme.Colors.textSecondary)
                            }
                            Color.clear
                                .frame(height: 1)
                                .id(Self.bottomAnchor)
                        }
                        .font(Typography.mono(.regular))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                    }
                    .background(Theme.Colors.mainBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.control))
                    .frame(height: 320)
                    .onAppear {
                        proxy.scrollTo(Self.bottomAnchor, anchor: .bottom)
                    }
                    .onChange(of: model.lines) { _ in
                        guard model.followsTail else { return }
                        proxy.scrollTo(Self.bottomAnchor, anchor: .bottom)
                    }
                }
            }
        }
    }

    // MARK: - Action area

    private var controls: some View {
        HStack(spacing: 16) {
            Text(CreatorCopy.pluginsLogFollow)
                .font(Typography.caption(.regular))
                .foregroundStyle(Theme.Colors.textMuted)
            SVSwitch(isOn: $model.followsTail, label: CreatorCopy.pluginsLogFollow)
            Spacer(minLength: 0)
            SVOverlayButton(title: CreatorCopy.pluginsLogClear) {
                Task { await model.clear() }
            }
            SVOverlayButton(title: model.copied ? CreatorCopy.pluginsLogCopied : CreatorCopy.pluginsLogCopy,
                     disabled: model.lines.isEmpty) {
                model.copyAll()
            }
        }
    }
}
