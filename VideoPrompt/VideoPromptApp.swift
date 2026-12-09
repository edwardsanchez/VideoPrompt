import SwiftUI

@main
struct VideoPromptApp: App {
    @AppStorage(GestureGuide.hasSeenKey) private var hasSeenGestureGuide = false

    init() {
        AppDependencies.configureForUITestingIfNeeded()
        if !AppDependencies.isUITesting {
            SandboxSettingsImport.runIfNeeded()
        }
    }

    var body: some Scene {
        DocumentGroup { document in
            VideoDocumentView(document: document)
        } makeReadableDocument: { configuration, _ in
            VideoDocument(configuration: configuration)
        }
        .defaultSize(width: 960, height: 640)
        .commands {
            PlaybackCommands()
            FeedbackCommands()
            HelpCommands()
        }

        Window("VideoPrompt Gestures", id: GestureGuide.windowID) {
            GestureGuideView()
        }
        .windowResizability(.contentSize)
        .windowStyle(.hiddenTitleBar)
        .defaultLaunchBehavior(hasSeenGestureGuide ? .suppressed : .presented)
        .restorationBehavior(.disabled)
        .commandsRemoved()

        Settings {
            SettingsView()
        }
    }
}
