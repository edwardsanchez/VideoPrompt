import SwiftUI

/// A review that records in takes: start, pause, resume, then finish. Single videos, single
/// images, and image batches share the same controls.
@MainActor
protocol RecordingSession {
    var isRecording: Bool { get }
    var isRequestingPermission: Bool { get }
    var isTranscribing: Bool { get }
    var isFinishing: Bool { get }
    var hasTakes: Bool { get }
    var canRecord: Bool { get }
    var canFinish: Bool { get }
    /// Seconds recorded across all takes, excluding pauses.
    var elapsed: Double { get }
    var microphoneLevel: Double { get }
    func toggleRecording()
    func finishReview()
}

extension RecordingSession {
    var recordTitle: String {
        isRecording ? "Pause Recording" : (hasTakes ? "Resume Recording" : "Start Recording")
    }
}

/// The toolbar's Start, Pause, or Resume Recording button.
struct RecordButton<Session: RecordingSession>: View {
    let session: Session
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button {
            session.toggleRecording()
        } label: {
            Label(session.recordTitle, systemImage: session.isRecording ? "pause.circle.fill" : "record.circle")
                .background {
                    if session.isRecording && colorScheme == .light {
                        Circle().fill(.black.opacity(0.65)).padding(0.5)
                    }
                }
        }
        .foregroundStyle(session.isRecording ? Color.white : Color.red)
        .disabled(!session.canRecord)
        .help("\(session.recordTitle) (⇧⌘R)")
    }
}

struct FinishReviewButton<Session: RecordingSession>: View {
    let session: Session

    var body: some View {
        Button {
            session.finishReview()
        } label: {
            Text("Finish Review")
                .padding(.horizontal, 8)
        }
        .disabled(!session.canFinish)
    }
}

/// Shows whether the microphone is live, the time recorded, and background work.
struct RecordingStatus<Session: RecordingSession>: View {
    let session: Session
    let compact: Bool

    var body: some View {
        HStack(spacing: 6) {
            if session.isRecording {
                Image(systemName: "mic.fill").foregroundStyle(.red)
                if !compact { MicrophoneWaveform { session.microphoneLevel } }
                TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                    Text(Timecode.elapsedString(for: session.elapsed)).monospacedDigit()
                }
            } else if session.isRequestingPermission {
                Text("Waiting for microphone…")
            } else if session.isFinishing || session.isTranscribing {
                ProgressView().controlSize(.small)
                Text(session.isTranscribing ? "Transcribing…" : "Exporting…")
            } else if session.hasTakes {
                Text("Paused \(Timecode.elapsedString(for: session.elapsed))")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Rounded bars that scroll left as the microphone picks up sound, so it's clear it's listening.
struct MicrophoneWaveform: View {
    let level: () -> Double

    private static let barCount = 16
    private static let height: CGFloat = 16
    @State private var levels = Array(repeating: 0.0, count: barCount)

    var body: some View {
        HStack(spacing: 2) {
            ForEach(levels.indices, id: \.self) { index in
                Capsule()
                    .frame(width: 2.5, height: max(3, levels[index] * Self.height))
            }
        }
        .frame(height: Self.height)
        .foregroundStyle(.primary)
        .animation(.smooth(duration: 0.1), value: levels)
        .task {
            while !Task.isCancelled {
                levels.removeFirst()
                levels.append(level())
                try? await Task.sleep(for: .milliseconds(80))
            }
        }
        .accessibilityHidden(true)
    }
}
