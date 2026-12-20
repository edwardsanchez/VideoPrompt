import AppKit
import SwiftUI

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
        if capture.transcriptionError != nil {
            Button("Discard…", role: .destructive) { model.requestDiscard() }
                .disabled(!capture.canDiscard)
            Button("Retry") { capture.retryTranscription() }
                .accessibilityIdentifier("capture.retry")
        } else {
            switch capture.phase {
            case .finalizing:
                Button("Discard…", role: .destructive) { model.requestDiscard() }
            case .readyToSave, .saveFailed:
                Button("Discard…", role: .destructive) { model.requestDiscard() }
                Button(capture.isSaveFailure ? "Try Again" : "Save") { capture.save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!capture.canSave)
                    .accessibilityIdentifier("capture.save")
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
    }

    private struct Content {
        var symbol: String
        var tint: Color
        var title: String
        var detail: String?
    }

    private var content: Content? {
        if let message = capture.transcriptionError {
            return Content(symbol: "exclamationmark.triangle.fill", tint: .yellow, title: "Transcription failed.", detail: message)
        }
        return switch capture.phase {
        case .finalizing:
            Content(symbol: "waveform", tint: .secondary, title: "Finalizing transcript…", detail: "You can keep reviewing the \(model.source.displayKind) while this finishes.")
        case .readyToSave:
            capture.isSaving || capture.saveConflict != nil ? nil
                : Content(symbol: "doc.badge.ellipsis", tint: .orange, title: "This feedback hasn’t been saved.", detail: "Save it next to the \(model.source.displayKind) as a JSON file for a coding agent, or discard it to record again.")
        case .saveFailed(let message):
            Content(symbol: "exclamationmark.triangle.fill", tint: .yellow, title: "The feedback file couldn’t be saved.", detail: message)
        case .idle:
            capture.lastSavedURL.map {
                Content(symbol: "checkmark.circle.fill", tint: .green, title: "Saved “\($0.lastPathComponent)” next to the \(model.source.displayKind).", detail: nil)
            }
        case .recording, .paused, .requestingPermission:
            nil
        }
    }
}
