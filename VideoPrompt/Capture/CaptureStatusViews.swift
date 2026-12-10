import AppKit
import SwiftUI

/// The toolbar's Start/Stop Recording button: a red record or stop icon.
struct RecordButton: View {
    let capture: FeedbackCaptureController

    var body: some View {
        Button {
            capture.toggleRecording()
        } label: {
            if capture.isRecording {
                Label("Stop Recording", systemImage: "stop.circle.fill")
            } else {
                Label("Start Recording", systemImage: "record.circle")
            }
        }
        .labelStyle(.iconOnly)
        .foregroundStyle(.red)
        .disabled(!capture.canStartRecording && !capture.canStopRecording)
        .help(capture.isRecording ? "Stop recording and transcribe (⇧⌘R)" : "Record spoken feedback and marks (⇧⌘R)")
        .accessibilityIdentifier("toolbar.record")
    }
}

/// Shows whether the microphone is live and when the transcript is being finalized.
struct CaptureStatusView: View {
    let capture: FeedbackCaptureController

    var body: some View {
        switch capture.phase {
        case .recording:
            HStack(spacing: 6) {
                Image(systemName: "mic.fill")
                    .foregroundStyle(.red)
                    .symbolEffect(.pulse, options: .repeating)
                MicrophoneWaveform(capture: capture)
                TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                    Text("Recording \(Timecode.elapsedString(for: capture.recordingElapsed))")
                        .monospacedDigit()
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Microphone recording")
            .accessibilityIdentifier("capture.status")
        case .requestingPermission:
            Text("Waiting for microphone…")
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("capture.status")
        case .finalizing:
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.small)
                Text("Finalizing transcript…")
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("capture.status")
        default:
            EmptyView()
        }
    }
}

/// Rounded bars that scroll left as the microphone picks up sound, so it's clear it's listening.
struct MicrophoneWaveform: View {
    let capture: FeedbackCaptureController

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
                levels.append(capture.microphoneLevel)
                try? await Task.sleep(for: .milliseconds(80))
            }
        }
        .accessibilityHidden(true)
    }
}

/// A bar above the video that keeps an unsaved or failed capture available, or confirms a save.
struct CaptureBanner: View {
    let model: VideoWindowModel

    private var capture: FeedbackCaptureController { model.capture }

    var body: some View {
        if let content {
            HStack(spacing: 10) {
                Image(systemName: content.symbol)
                    .foregroundStyle(content.tint)
                    .imageScale(.large)
                VStack(alignment: .leading, spacing: 2) {
                    Text(content.title)
                        .fontWeight(.medium)
                    if let detail = content.detail {
                        Text(detail)
                            .foregroundStyle(.secondary)
                            .lineLimit(3)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                actions
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.bar)
            .overlay(alignment: .bottom) { Divider() }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("capture.banner")
        }
    }

    @ViewBuilder
    private var actions: some View {
        switch capture.phase {
        case .finalizing:
            Button("Discard…", role: .destructive) { model.requestDiscard() }
        case .readyToSave, .saveFailed:
            Button("Discard…", role: .destructive) { model.requestDiscard() }
            Button(capture.isSaveFailure ? "Try Again" : "Save") { capture.save() }
                .keyboardShortcut(.defaultAction)
                .disabled(!capture.canSave)
                .accessibilityIdentifier("capture.save")
        case .transcriptionFailed:
            Button("Discard…", role: .destructive) { model.requestDiscard() }
            Button("Retry") { capture.retryTranscription() }
                .accessibilityIdentifier("capture.retry")
        case .idle:
            if let url = capture.lastSavedURL {
                Button("Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
            }
        default:
            EmptyView()
        }
    }

    private struct Content {
        var symbol: String
        var tint: Color
        var title: String
        var detail: String?
    }

    private var content: Content? {
        switch capture.phase {
        case .finalizing:
            Content(symbol: "waveform", tint: .secondary, title: "Finalizing transcript…", detail: "You can keep reviewing the \(model.source.displayKind) while this finishes.")
        case .readyToSave:
            capture.isSaving || capture.saveConflict != nil ? nil
                : Content(symbol: "doc.badge.ellipsis", tint: .orange, title: "This feedback hasn’t been saved.", detail: "Save it next to the \(model.source.displayKind) as a JSON file for a coding agent, or discard it to record again.")
        case .transcriptionFailed(let message):
            Content(symbol: "exclamationmark.triangle.fill", tint: .yellow, title: "Transcription failed.", detail: message)
        case .saveFailed(let message):
            Content(symbol: "exclamationmark.triangle.fill", tint: .yellow, title: "The feedback file couldn’t be saved.", detail: message)
        case .idle:
            capture.lastSavedURL.map {
                Content(symbol: "checkmark.circle.fill", tint: .green, title: "Saved “\($0.lastPathComponent)” next to the \(model.source.displayKind).", detail: nil)
            }
        case .recording, .requestingPermission:
            nil
        }
    }
}
