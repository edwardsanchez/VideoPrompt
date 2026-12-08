import SwiftUI

/// Transport, scrubber, and the time and frame readouts.
struct PlaybackControlsView: View {
    let playback: PlaybackController

    var body: some View {
        VStack(spacing: 6) {
            ScrubberView(playback: playback)
            HStack(spacing: 12) {
                TransportButtons(playback: playback)
                Spacer(minLength: 8)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 16) {
                        TimeReadout(playback: playback)
                        FrameReadout(playback: playback)
                    }
                    VStack(alignment: .trailing, spacing: 2) {
                        TimeReadout(playback: playback)
                        FrameReadout(playback: playback)
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

private struct ScrubberView: View {
    let playback: PlaybackController

    var body: some View {
        Slider(
            value: Binding(
                get: { playback.currentTime },
                set: { playback.scrub(to: $0) }
            ),
            in: 0...max(playback.duration, 0.001)
        ) {
            Text("Playback Position")
        } onEditingChanged: { isEditing in
            if isEditing {
                playback.beginScrubbing()
            } else {
                playback.endScrubbing()
            }
        }
        .labelsHidden()
        .controlSize(.small)
        .accessibilityValue(Timecode.displayString(for: playback.currentTime))
        .accessibilityIdentifier("playback.scrubber")
    }
}

private struct TransportButtons: View {
    let playback: PlaybackController

    var body: some View {
        HStack(spacing: 4) {
            Button("Previous Frame", systemImage: "backward.frame.fill") {
                playback.stepFrame(by: -1)
            }
            .help("Previous Frame (←)")
            .accessibilityIdentifier("playback.previousFrame")

            Button(playback.isPlaying ? "Pause" : "Play", systemImage: playback.isPlaying ? "pause.fill" : "play.fill") {
                playback.togglePlayPause()
            }
            .font(.title2)
            .frame(width: 32)
            .help(playback.isPlaying ? "Pause (Space)" : "Play (Space)")
            .accessibilityIdentifier("playback.playPause")

            Button("Next Frame", systemImage: "forward.frame.fill") {
                playback.stepFrame(by: 1)
            }
            .help("Next Frame (→)")
            .accessibilityIdentifier("playback.nextFrame")
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .imageScale(.large)
    }
}

private struct TimeReadout: View {
    let playback: PlaybackController

    var body: some View {
        let includeHours = playback.duration >= 3600
        let current = Timecode.displayString(for: playback.currentTime, includeHours: includeHours)
        let total = Timecode.displayString(for: playback.duration, includeHours: includeHours)
        Text("\(current) / \(total)")
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .accessibilityLabel("Time")
            .accessibilityValue("\(current) of \(total)")
            .accessibilityIdentifier("playback.time")
    }
}

private struct FrameReadout: View {
    let playback: PlaybackController

    var body: some View {
        Group {
            switch playback.frameIndexState {
            case .indexing:
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.mini)
                    Text("Indexing frames…")
                }
            case .ready(let index):
                Text("Frame \(playback.currentFrameNumber ?? 1, format: .number) / \(index.frameCount, format: .number)")
            case .failed:
                Text("Frame count unavailable")
            }
        }
        .monospacedDigit()
        .foregroundStyle(.secondary)
        .help(frameHelp)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isStaticText)
        .accessibilityLabel("Frame")
        .accessibilityValue(accessibilityValue)
        .accessibilityIdentifier("playback.frame")
    }

    private var accessibilityValue: String {
        switch playback.frameIndexState {
        case .indexing: "Indexing frames"
        case .ready(let index): "\(playback.currentFrameNumber ?? 1) of \(index.frameCount)"
        case .failed: "Unavailable"
        }
    }

    private var frameHelp: String {
        if case .failed(let message) = playback.frameIndexState { return message }
        return "Frame numbers come from the video’s own timestamps."
    }
}
