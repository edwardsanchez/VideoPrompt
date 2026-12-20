import SwiftUI

/// Playback menu: acts on the focused video window.
struct PlaybackCommands: Commands {
    @FocusedValue(\.videoWindow) private var window

    var body: some Commands {
        CommandMenu("Playback") {
            Button(window?.playback?.isPlaying == true ? "Pause" : "Play") {
                window?.playback?.togglePlayPause()
            }
            .keyboardShortcut(.space, modifiers: [])
            .disabled(window?.playback == nil)

            Divider()

            Button("Previous Frame") {
                window?.playback?.stepFrame(by: -1)
            }
            .keyboardShortcut(.leftArrow, modifiers: [])
            .disabled(window?.playback == nil)

            Button("Next Frame") {
                window?.playback?.stepFrame(by: 1)
            }
            .keyboardShortcut(.rightArrow, modifiers: [])
            .disabled(window?.playback == nil)

            Divider()

            Button("Go to Beginning") {
                window?.playback?.goToBeginning()
            }
            .keyboardShortcut(.leftArrow, modifiers: .command)
            .disabled(window?.playback == nil)
        }
    }
}

/// Feedback menu: recording and saving for the focused video window.
struct FeedbackCommands: Commands {
    @FocusedValue(\.videoWindow) private var window
    @FocusedValue(\.imageBatch) private var batch
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandMenu("Feedback") {
            if let batch {
                BatchFeedbackCommands(model: batch)
            } else {
                Button(window?.capture.recordTitle ?? "Start Recording") {
                    window?.capture.toggleRecording()
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(window?.capture.canRecord != true)

                Divider()

                // One item, because finishing and saving again share a shortcut and never overlap.
                Button(window?.capture.canSave == true ? "Save Feedback" : "Finish Review") {
                    guard let capture = window?.capture else { return }
                    if capture.canSave { capture.save() } else { capture.finishReview() }
                }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(!(window?.capture.canFinish == true || window?.capture.canSave == true))

                Button("Retry Transcription") {
                    window?.capture.retryTranscription()
                }
                .disabled(window?.capture.canRetryTranscription != true)

                Button("Discard Feedback…") {
                    window?.requestDiscard()
                }
                .disabled(window?.capture.canDiscard != true)
            }

            Divider()

            Button("Annotation Gestures…") {
                openWindow(id: GestureGuide.windowID)
            }
        }
    }
}

/// Help menu: the same gesture guide shown on first launch.
struct HelpCommands: Commands {
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .help) {
            Button("VideoPrompt Gestures") {
                openWindow(id: GestureGuide.windowID)
            }
            .keyboardShortcut("?", modifiers: .command)
        }
    }
}
