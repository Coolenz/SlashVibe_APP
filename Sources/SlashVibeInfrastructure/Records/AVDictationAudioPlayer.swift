import AVFoundation
import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

/// AVAudioPlayer adapter for dictation audio playback.
/// By contract it is called single-threaded from the UI layer (MainActor); no concurrent access from background threads.
public final class AVDictationAudioPlayer: NSObject, AVAudioPlayerDelegate, @preconcurrency DictationAudioPlaybackPort, @unchecked Sendable {
    private static let endTolerance: TimeInterval = 0.05

    private var player: AVAudioPlayer?
    private var currentURL: URL?

    public override init() {
        super.init()
    }

    @discardableResult
    public func togglePlayback(url: URL) -> DictationPlaybackState? {
        if let player, currentURL == url, !player.isPlaying, isAtEnd(player) {
            unloadCurrentPlayer()
        }
        guard let player = player(for: url) else { return nil }

        if player.isPlaying {
            player.pause()
        } else {
            player.play()
        }
        return playbackState()
    }

    @discardableResult
    public func seekPlayback(url: URL, to time: TimeInterval) -> DictationPlaybackState? {
        let wasPlaying = currentURL == url && player?.isPlaying == true
        guard let player = player(for: url) else { return nil }

        let finiteTime = time.isFinite ? time : 0
        player.currentTime = min(max(finiteTime, 0), player.duration)
        let landedAtEnd = isAtEnd(player)
        if landedAtEnd {
            player.currentTime = 0
        } else if wasPlaying {
            player.play()
        }
        return playbackState()
    }

    public func stopPlayback() {
        unloadCurrentPlayer()
    }

    public func playbackState() -> DictationPlaybackState? {
        guard let player else { return nil }
        if !player.isPlaying, isAtEnd(player) {
            unloadCurrentPlayer()
            return nil
        }
        return DictationPlaybackState(
            isPlaying: player.isPlaying,
            currentTime: player.currentTime,
            duration: player.duration
        )
    }

    public func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        guard self.player === player else { return }
        unloadCurrentPlayer()
    }

    private func player(for url: URL) -> AVAudioPlayer? {
        if let player, currentURL == url {
            return player
        }

        stopPlayback()
        do {
            let newPlayer = try AVAudioPlayer(contentsOf: url)
            newPlayer.delegate = self
            newPlayer.prepareToPlay()
            player = newPlayer
            currentURL = url
            return newPlayer
        } catch {
            stopPlayback()
            return nil
        }
    }

    private func unloadCurrentPlayer() {
        player?.delegate = nil
        player?.stop()
        player?.currentTime = 0
        player = nil
        currentURL = nil
    }

    private func isAtEnd(_ player: AVAudioPlayer) -> Bool {
        guard player.duration > 0 else { return false }
        let tolerance = min(Self.endTolerance, max(0.001, player.duration * 0.01))
        return player.currentTime >= player.duration - tolerance
    }
}
