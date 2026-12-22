import AppKit
import SwiftUI
import Testing
import Vision
@testable import VideoPrompt

@MainActor
struct MicrophoneSettingsViewTests {
    // Keep Vision's first-run model setup out of routine unit tests.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["VIDEOPROMPT_RENDER_SETTINGS"] == "1"))
    func microphonePickerShowsTheSystemDeviceAndOverride() async throws {
        let suite = "VideoPrompt.picker.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let wireless = Microphone(id: "wireless", name: "Wireless microphone", channels: 2)
        let builtIn = Microphone(id: "builtin", name: "MacBook Pro Microphone", channels: 1)
        let settings = MicrophoneSettings(defaults: defaults) {
            MicrophoneList(devices: [builtIn, wireless], defaultID: wireless.id)
        }
        let view = NSHostingView(rootView: SettingsView(
            defaults: defaults, microphones: settings, storage: VocabularyStorage(suiteName: suite),
            keychain: KeychainStore(service: suite)
        ))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: view.fittingSize),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = view
        defer { window.contentView = nil }
        // SwiftUI draws this picker directly. Check the actual labels without activating a window.
        func renderedText() async throws -> String {
            view.layoutSubtreeIfNeeded()
            let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let image = try #require(bitmap.cgImage)
            let request = RecognizeTextRequest()
            let lines = try await request.perform(on: image)
            return lines.compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
        }
        let systemTitle = "System Default (Wireless microphone)"
        try await Task.sleep(for: .milliseconds(200))
        let initial = try await renderedText()
        #expect(initial.contains(systemTitle))
        #expect(!initial.contains("Output"))
        settings.selection = builtIn.id
        try await Task.sleep(for: .milliseconds(200))
        let selected = try await renderedText()
        #expect(selected.contains(builtIn.name))
        #expect(!selected.contains("System Default"))
    }
}
