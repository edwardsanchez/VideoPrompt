import SwiftUI

@main
struct VideoPromptApp: App {
    @NSApplicationDelegateAdaptor(DocumentOpenDelegate.self) private var documentOpenDelegate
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
            ImageZoomCommands()
            NotesCommands()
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

/// Finder and Dock opens arrive as a single request before AppKit splits them into documents.
@MainActor
final class DocumentOpenDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        // SwiftUI's DocumentGroup consumes application(_:open:) before the adapted delegate.
        NSAppleEventManager.shared().setEventHandler(
            self, andSelector: #selector(openDocuments(_:reply:)),
            forEventClass: AEEventClass(kCoreEventClass), andEventID: AEEventID(kAEOpenDocuments)
        )
    }

    @objc private func openDocuments(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        guard let list = event.paramDescriptor(forKeyword: keyDirectObject), list.numberOfItems > 0 else { return }
        let urls = (1...list.numberOfItems).compactMap { list.atIndex($0)?.fileURLValue }

        Task {
            do {
                let documents = try await Self.documents(for: urls, in: AppDependencies.batchDirectory)
                for url in documents {
                    do {
                        _ = try await NSDocumentController.shared.openDocument(withContentsOf: url, display: true)
                    } catch {
                        NSApp.presentError(error)
                    }
                }
            } catch {
                NSApp.presentError(error)
            }
        }
    }

    static func documents(for urls: [URL], in root: URL) async throws -> [URL] {
        guard urls.count > 1, urls.allSatisfy(VideoMetadata.isImageURL) else { return urls }
        return [try await BatchStore.create(urls: urls, in: root)]
    }
}
