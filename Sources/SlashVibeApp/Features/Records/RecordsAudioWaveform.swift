import SlashVibeDomain
import SwiftUI

/// The scrub preview must be held until the async seek has been committed; the generation prevents an old seek finishing and clearing a new round of dragging.
struct RecordsWaveformScrubState: Equatable {
    private(set) var previewFraction: CGFloat?
    private(set) var generation = 0
    private var isDragging = false

    mutating func update(fraction: CGFloat) {
        if !isDragging {
            generation += 1
            isDragging = true
        }
        previewFraction = Self.clamped(fraction)
    }

    @discardableResult
    mutating func end(fraction: CGFloat) -> Int {
        if !isDragging {
            generation += 1
        }
        previewFraction = Self.clamped(fraction)
        isDragging = false
        return generation
    }

    mutating func completeSeek(generation completedGeneration: Int) {
        guard generation == completedGeneration, !isDragging else { return }
        previewFraction = nil
    }

    private static func clamped(_ fraction: CGFloat) -> CGFloat {
        min(1, max(0, fraction))
    }
}

/// Decoding keeps enough time detail, and drawing aggregates by the actual pixel width, without generating a simulated waveform.
enum RecordsWaveformMetrics {
    static let barCount = 512

    static func displayAmplitudes(peaks: [Float], count: Int) -> [CGFloat] {
        guard !peaks.isEmpty, count > 0 else { return [] }
        let count = min(count, peaks.count)
        return (0..<count).map { index in
            let start = index * peaks.count / count
            let end = (index + 1) * peaks.count / count
            let peak = peaks[start..<end].filter { $0.isFinite }.max() ?? 0
            // Square-root amplitude display reveals quiet speech without changing its time axis.
            // True silence stays zero; no random, decorative, or synthetic samples.
            return CGFloat(sqrt(min(1, max(0, peak))))
        }
    }
}

/// Real audio envelope with a continuous playhead and click/drag seeking.
struct RecordsAudioWaveform: View {
    @Environment(\.locale) private var interfaceLocale
    let peaks: [Float]
    var isUnavailable = false
    let currentTime: TimeInterval
    let duration: TimeInterval
    @Binding var scrubState: RecordsWaveformScrubState
    let onSeek: @MainActor (TimeInterval) async -> Void

    var body: some View {
        let _ = interfaceLocale
        GeometryReader { proxy in
            Canvas { context, size in
                let amplitudes = RecordsWaveformMetrics.displayAmplitudes(peaks: peaks, count: max(1, Int(size.width / 4)))
                let progressX = size.width * displayedFraction
                if amplitudes.isEmpty {
                    let baseline = Path(CGRect(x: 0, y: size.height / 2, width: size.width, height: 1))
                    context.fill(baseline, with: .color(Theme.Colors.nightBorder))
                } else {
                    let stride = size.width / CGFloat(amplitudes.count)
                    // The subpaths of a single fill are committed in batches (64 per batch): on macOS the on-screen Canvas renderer,
                    // under a wide canvas (≥512px tile), covers one extra column for each rounded rectangle of a multi-subpath Path,
                    // visible from about the 129th bar on a 1x display; offscreen CG rendering does not have this defect.
                    var playedContext = context
                    playedContext.clip(to: Path(CGRect(x: 0, y: 0, width: progressX, height: size.height)))
                    var batchStart = 0
                    while batchStart < amplitudes.count {
                        let batchEnd = min(amplitudes.count, batchStart + 64)
                        var batch = Path()
                        for index in batchStart..<batchEnd {
                            let height = max(2, amplitudes[index] * (size.height - 4))
                            batch.addRoundedRect(
                                in: CGRect(x: CGFloat(index) * stride, y: (size.height - height) / 2,
                                           width: min(2, stride * 0.6), height: height),
                                cornerSize: CGSize(width: 1, height: 1)
                            )
                        }
                        context.fill(batch, with: .color(Theme.Colors.textMuted.opacity(0.5)))
                        playedContext.fill(batch, with: .color(Theme.Colors.logoAccent))
                        batchStart = batchEnd
                    }
                    let cursor = Path(CGRect(x: min(size.width - 1, progressX), y: 1, width: 1, height: size.height - 2))
                    context.fill(cursor, with: .color(Theme.Colors.textPrimary.opacity(0.8)))
                }
            }
            .overlay {
                if peaks.isEmpty {
                    Text(isUnavailable ? CreatorCopy.waveformUnavailable : CreatorCopy.waveformLoading)
                        .font(Typography.micro())
                        .foregroundStyle(Theme.Colors.textMuted)
                        .padding(.horizontal, Theme.Spacing.sm).background(Theme.Colors.cardFill)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            .gesture(seekGesture(trackWidth: proxy.size.width))
        }
        .frame(height: 36)
        .accessibilityElement()
        .accessibilityLabel(L10n.AppRecords.recordsSeekAccessibility)
        .accessibilityValue(timeLabel)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment:
                Task { @MainActor in
                    await onSeek(min(duration, displayedTime + 5))
                }
            case .decrement:
                Task { @MainActor in
                    await onSeek(max(0, displayedTime - 5))
                }
            @unknown default:
                break
            }
        }
    }

    private var displayedFraction: CGFloat {
        if let previewFraction = scrubState.previewFraction { return previewFraction }
        guard duration > 0 else { return 0 }
        return min(1, max(0, CGFloat(currentTime / duration)))
    }

    private var timeLabel: String {
        RecordsDurationFormatting.rangeLabel(current: displayedTime, duration: duration)
    }

    private var displayedTime: TimeInterval {
        guard let previewFraction = scrubState.previewFraction else { return currentTime }
        return duration * TimeInterval(previewFraction)
    }

    private func seekGesture(trackWidth: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                guard duration > 0, trackWidth > 0 else { return }
                scrubState.update(fraction: value.location.x / trackWidth)
            }
            .onEnded { value in
                guard duration > 0, trackWidth > 0 else { return }
                let fraction = min(1, max(0, value.location.x / trackWidth))
                let generation = scrubState.end(fraction: fraction)
                Task { @MainActor in
                    await onSeek(duration * TimeInterval(fraction))
                    scrubState.completeSeek(generation: generation)
                }
            }
    }
}
