import SlashVibeDomain
import SwiftUI

enum RecordsPlaybackAnchorVisibility {
    enum Placement: Equatable {
        case top
        case bottom
    }

    static func placement(
        hasPlayback: Bool,
        hasMeasuredPlayingCard: Bool,
        playingCardFrame: CGRect?,
        viewportSize: CGSize
    ) -> Placement? {
        guard hasPlayback, hasMeasuredPlayingCard,
              viewportSize.width > 0, viewportSize.height > 0,
              let playingCardFrame else { return nil }
        if playingCardFrame.maxY <= 0 { return .top }
        if playingCardFrame.minY >= viewportSize.height { return .bottom }
        return nil
    }

    static func shouldShow(
        hasPlayback: Bool,
        hasMeasuredPlayingCard: Bool,
        playingCardFrame: CGRect?,
        viewportSize: CGSize
    ) -> Bool {
        placement(
            hasPlayback: hasPlayback,
            hasMeasuredPlayingCard: hasMeasuredPlayingCard,
            playingCardFrame: playingCardFrame,
            viewportSize: viewportSize
        ) != nil
    }
}
