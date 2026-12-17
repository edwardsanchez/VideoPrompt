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
            OpenBatchCommands()
            PlaybackCommands()
            FeedbackCommands()
            HelpCommands()
        }

        DocumentGroup { (document: BatchDocument) in
            if let model = document.model {
                ImageBatchView(model: model)
            } else {
                ProgressView("Opening Image Batch…")
            }
        } makeReadableDocument: { _, _ in
            BatchDocument(root: AppDependencies.batchDirectory)
        }
        .defaultSize(width: 1080, height: 720)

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
