import SwiftUI

/// Playback menu: acts on the focused video window.
struct PlaybackCommands: Commands {
    @FocusedValue(\.videoWindow) private var window

    var body: some Commands {
        CommandMenu("Playback") {
            Button(window?.playback.isPlaying == true ? "Pause" : "Play") {
                window?.playback.togglePlayPause()
            }
            .keyboardShortcut(.space, modifiers: [])
            .disabled(window == nil)

            Divider()

            Button("Previous Frame") {
                window?.playback.stepFrame(by: -1)
            }
            .keyboardShortcut(.leftArrow, modifiers: [])
            .disabled(window == nil)

            Button("Next Frame") {
                window?.playback.stepFrame(by: 1)
            }
            .keyboardShortcut(.rightArrow, modifiers: [])
            .disabled(window == nil)

            Divider()

            Button("Go to Beginning") {
                window?.playback.goToBeginning()
            }
            .keyboardShortcut(.leftArrow, modifiers: .command)
            .disabled(window == nil)
        }
    }
}

/// Feedback menu: recording, saving, and the annotation tools for the focused video window.
struct FeedbackCommands: Commands {
    @FocusedValue(\.videoWindow) private var window
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandMenu("Feedback") {
            Button(window?.capture.isRecording == true ? "Stop Recording" : "Start Recording") {
                window?.capture.toggleRecording()
            }
            .keyboardShortcut("r", modifiers: [.command, .shift])
            .disabled(!(window?.capture.canStartRecording == true || window?.capture.canStopRecording == true))

            Divider()

            Button("Save Feedback…") {
                window?.capture.presentSaveDialog()
            }
            .keyboardShortcut("e", modifiers: [.command, .shift])
            .disabled(window?.capture.canSave != true)

            Button("Retry Transcription") {
                window?.capture.retryTranscription()
            }
            .disabled(window?.capture.canRetryTranscription != true)

            Button("Discard Feedback…") {
                window?.requestDiscard()
            }
            .disabled(window?.capture.canDiscard != true)

            Divider()

            Section("Annotation Tool") {
                ForEach(Array(AnnotationTool.allCases.enumerated()), id: \.element) { offset, tool in
                    Toggle(
                        "\(tool.title) — \(tool.gestureDescription)",
                        isOn: Binding(
                            get: { window?.selectedTool == tool },
                            set: { if $0 { window?.selectedTool = tool } }
                        )
                    )
                    .keyboardShortcut(KeyEquivalent(Character(String(offset + 1))), modifiers: .command)
                    .disabled(window == nil)
                }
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
