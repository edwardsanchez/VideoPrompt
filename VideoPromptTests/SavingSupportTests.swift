import Foundation
import Testing
@testable import VideoPrompt

struct FeedbackFileWriterTests {
    @Test func numbersGoBeforeTheExtension() {
        #expect(FeedbackFileWriter.numberedName("Demo Feedback.json", 2) == "Demo Feedback 2.json")
        #expect(FeedbackFileWriter.numberedName("Notes", 3) == "Notes 3")
    }

    @Test func createNewRefusesToOverwrite() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "WriterTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = try await FeedbackFileWriter.write(Data("a".utf8), named: "F.json", in: directory, mode: .createNew)

        await #expect(throws: CocoaError.self) {
            try await FeedbackFileWriter.write(Data("b".utf8), named: "F.json", in: directory, mode: .createNew)
        }
        let kept = try await FeedbackFileWriter.write(Data("c".utf8), named: "F.json", in: directory, mode: .keepBoth)
        #expect(kept.lastPathComponent == "F 2.json")
        #expect(try Data(contentsOf: directory.appending(path: "F.json")) == Data("a".utf8))
    }
}

struct MicrophoneLevelTests {
    @Test func decibelsMapToZeroThroughOne() {
        #expect(MicrophoneRecorder.level(decibels: -160) == 0)
        #expect(MicrophoneRecorder.level(decibels: -50) == 0)
        #expect(MicrophoneRecorder.level(decibels: 0) == 1)
        #expect(abs(MicrophoneRecorder.level(decibels: -27.5) - 0.5) < 1e-9)
        #expect(MicrophoneRecorder.level(decibels: -.infinity) == 0)
    }
}

@MainActor
struct SandboxSettingsImportTests {
    @Test func copiesKnownSettingsOnceWithoutOverwriting() throws {
        let suite = "app.amorfati.VideoPrompt.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let plist = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).plist")
        defer { try? FileManager.default.removeItem(at: plist) }
        let old: [String: Any] = [
            TranscriptionProvider.defaultsKey: "elevenlabs",
            VocabularyStorage.defaultsKey: Data("[]".utf8),
            GestureGuide.hasSeenKey: true,
            "unrelated": "x",
        ]
        try PropertyListSerialization.data(fromPropertyList: old, format: .binary, options: 0).write(to: plist)
        defaults.set(false, forKey: GestureGuide.hasSeenKey)

        SandboxSettingsImport.runIfNeeded(defaults: defaults, from: plist)

        #expect(defaults.string(forKey: TranscriptionProvider.defaultsKey) == "elevenlabs")
        #expect(defaults.data(forKey: VocabularyStorage.defaultsKey) == Data("[]".utf8))
        #expect(defaults.bool(forKey: GestureGuide.hasSeenKey) == false, "Existing values win")
        #expect(defaults.object(forKey: "unrelated") == nil)

        defaults.removeObject(forKey: TranscriptionProvider.defaultsKey)
        SandboxSettingsImport.runIfNeeded(defaults: defaults, from: plist)
        #expect(defaults.object(forKey: TranscriptionProvider.defaultsKey) == nil, "Runs only once")
    }
}
