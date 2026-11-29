import SwiftUI

/// Notice in place of the built-in picture. `explainsMissingLibrary` is for a build without the firmware rendering library
/// (everything except `build_app.sh --firmware-screen`): it adds how to get the picture.
struct DeviceWindowUnavailableScreen: View {
    var explainsMissingLibrary = false

    var body: some View {
        if explainsMissingLibrary {
            VStack(spacing: 0) {
                deviceWindowNotice(AppCopy.firmwarePreviewUnavailable, symbol: "exclamationmark.triangle")
                Text(AppCopy.firmwarePreviewMissingHint)
                    .font(Typography.caption()).multilineTextAlignment(.center)
                    .foregroundStyle(Color.white.opacity(0.7))
                    .padding(.horizontal, Theme.Spacing.xxl)
                    .padding(.bottom, Theme.Spacing.lg)
            }
            .background(Color.black)
        } else {
            deviceWindowNotice(AppCopy.firmwarePreviewUnavailable, symbol: "exclamationmark.triangle")
        }
    }
}
