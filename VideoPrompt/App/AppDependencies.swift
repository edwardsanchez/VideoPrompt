import AVFAudio
import Foundation

/// Chooses the live microphone and transcription services, or deterministic fixtures when the
/// app is launched by UI tests in a Debug build.
enum AppDependencies {
    static let uiTestingArgument = "-VideoPromptUITesting"

    static var isUITesting: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains(uiTestingArgument)
        #else
        false
        #endif
    }

    /// Applies settings that UI tests pass through the launch environment. Launch arguments
    /// can't carry values here, because the document system would try to open them as files.
    static func configureForUITestingIfNeeded() {
        #if DEBUG
        guard isUITesting else { return }
        let environment = ProcessInfo.processInfo.environment
        let defaults = UserDefaults.standard
        defaults.register(defaults: ["ApplePersistenceIgnoreState": true])
        UserDefaults(suiteName: uiTestingSettingsSuite)?.removePersistentDomain(forName: uiTestingSettingsSuite)
        try? KeychainStore(service: uiTestingSettingsSuite).delete()
        if let guide = environment["VIDEOPROMPT_UITEST_GESTURE_GUIDE"] {
            defaults.set(guide != "show", forKey: GestureGuide.hasSeenKey)
        }
        #endif
    }

    /// The `UserDefaults` suite Settings uses, or `nil` for the standard one. UI tests get their
    /// own empty suite, so they never touch the person's real settings or word list.
    static var settingsSuiteName: String? {
        #if DEBUG
        if isUITesting { return uiTestingSettingsSuite }
        #endif
        return nil
    }

    static var settingsDefaults: UserDefaults {
        settingsSuiteName.flatMap(UserDefaults.init(suiteName:)) ?? .standard
    }

    /// Where Settings keeps the vocabulary.
    static var vocabularyStorage: VocabularyStorage {
        VocabularyStorage(suiteName: settingsSuiteName)
    }

    /// Where Settings keeps the ElevenLabs key. UI tests use a separate Keychain item.
    static var keychain: KeychainStore {
        #if DEBUG
        if isUITesting { return KeychainStore(service: uiTestingSettingsSuite) }
        #endif
        return KeychainStore()
    }

    #if DEBUG
    private static let uiTestingSettingsSuite = "app.amorfati.VideoPrompt.uitesting"
    #endif

    static var batchDirectory: URL {
        #if DEBUG
        if isUITesting, let path = ProcessInfo.processInfo.environment["VIDEOPROMPT_UITEST_BATCH_ROOT"] {
            return URL(filePath: path, directoryHint: .isDirectory)
        }
        #endif
        return URL.applicationSupportDirectory.appending(path: "VideoPrompt/Image Batches", directoryHint: .isDirectory)
    }

    /// Unfinished reviews of single images.
    static var imageReviewDirectory: URL {
        #if DEBUG
        if isUITesting {
            return FileManager.default.temporaryDirectory.appending(path: "VideoPromptUITesting/Image Reviews", directoryHint: .isDirectory)
        }
        #endif
        return URL.applicationSupportDirectory.appending(path: "VideoPrompt/Image Reviews", directoryHint: .isDirectory)
    }

    static let microphones = MicrophoneSettings(defaults: settingsDefaults)

    static func makeRecorder(destination: URL? = nil) -> any AudioRecording {
        #if DEBUG
        if isUITesting { return FixtureAudioRecorder(destination: destination) }
        #endif
        return MicrophoneRecorder(destination: destination, microphones: microphones)
    }

    static func makeTranscriptionFactory() -> any TranscriptionServiceFactory {
        #if DEBUG
        if isUITesting { return FixtureTranscriptionFactory() }
        #endif
        return SettingsTranscriptionServiceFactory(defaultsSuiteName: settingsSuiteName, keychain: keychain)
    }
}

#if DEBUG
/// Records silence on a wall clock instead of the microphone, so UI tests never need mic access.
final class FixtureAudioRecorder: AudioRecording {
    var onInterruption: ((AudioRecordingError) -> Void)?
    private let destination: URL?
    private var startedAt: ContinuousClock.Instant?

    init(destination: URL? = nil) {
        self.destination = destination
    }

    func requestPermission() async -> Bool { true }

    func start() throws(AudioRecordingError) {
        startedAt = .now
    }

    var currentTime: Double {
        guard let startedAt else { return 0 }
        let elapsed = ContinuousClock.now - startedAt
        return Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
    }

    /// A steady, speech-like wobble so screenshots show the waveform moving.
    var level: Double {
        guard startedAt != nil else { return 0 }
        let time = currentTime
        return 0.45 + 0.3 * sin(time * 9) * sin(time * 2.3)
    }

    func stop() throws(AudioRecordingError) -> RecordedAudio {
        guard startedAt != nil else { throw .notRecording }
        let duration = max(currentTime, 0.1)
        startedAt = nil
        let url = destination ?? CaptureStorage.newAudioURL()
        let sampleRate = 16_000.0
        guard let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: sampleRate, channels: 1, interleaved: true),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(duration * sampleRate))
        else { throw .couldNotStart }
        buffer.frameLength = buffer.frameCapacity
        do {
            let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatInt16, interleaved: true)
            try file.write(from: buffer)
        } catch {
            throw .couldNotStart
        }
        return RecordedAudio(url: url, duration: duration)
    }

    func cancel() {
        startedAt = nil
    }
}

/// Returns a fixed transcript covering the whole recording.
nonisolated struct FixtureTranscriptionService: TranscriptionService {
    func transcribe(_ audio: RecordedAudio) async throws -> TranscriptionOutput {
        let words = ["This", "is", "fixture", "feedback", "for", "UI", "tests."]
        let step = audio.duration / Double(words.count)
        return TranscriptionOutput(
            transcriber: "Fixture",
            locale: "en_US",
            segments: [
                TranscribedSegment(
                    text: words.joined(separator: " "),
                    start: 0,
                    end: audio.duration,
                    words: words.enumerated().map { offset, word in
                        TranscribedWord(text: word, start: Double(offset) * step, end: Double(offset + 1) * step, confidence: 0.9)
                    }
                ),
            ]
        )
    }
}

nonisolated struct FixtureTranscriptionFactory: TranscriptionServiceFactory {
    @MainActor func makeService() throws -> any TranscriptionService {
        FixtureTranscriptionService()
    }
}
#endif
