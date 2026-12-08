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
        if let guide = environment["VIDEOPROMPT_UITEST_GESTURE_GUIDE"] {
            defaults.set(guide != "show", forKey: GestureGuide.hasSeenKey)
        }
        defaults.set(TranscriptionProviderKind.appleSpeech.rawValue, forKey: TranscriptionProviderKind.defaultsKey)
        #endif
    }

    static func makeRecorder() -> any AudioRecording {
        #if DEBUG
        if isUITesting { return FixtureAudioRecorder() }
        #endif
        return MicrophoneRecorder()
    }

    static func makeTranscriptionFactory() -> any TranscriptionServiceFactory {
        #if DEBUG
        if isUITesting { return FixtureTranscriptionFactory() }
        #endif
        return SettingsTranscriptionServiceFactory()
    }
}

#if DEBUG
/// Records silence on a wall clock instead of the microphone, so UI tests never need mic access.
final class FixtureAudioRecorder: AudioRecording {
    private var startedAt: ContinuousClock.Instant?

    func requestPermission() async -> Bool { true }

    func start() throws(AudioRecordingError) {
        startedAt = .now
    }

    var currentTime: Double {
        guard let startedAt else { return 0 }
        let elapsed = ContinuousClock.now - startedAt
        return Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
    }

    func stop() throws(AudioRecordingError) -> RecordedAudio {
        guard startedAt != nil else { throw .notRecording }
        let duration = max(currentTime, 0.1)
        startedAt = nil
        let url = CaptureStorage.newAudioURL()
        let sampleRate = 16_000.0
        guard let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: sampleRate, channels: 1, interleaved: true),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(duration * sampleRate))
        else { throw .couldNotStart }
        buffer.frameLength = buffer.frameCapacity
        do {
            let file = try AVAudioFile(forWriting: url, settings: MicrophoneRecorder.settings, commonFormat: .pcmFormatInt16, interleaved: true)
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
        TranscriptionOutput(
            provider: .appleSpeech,
            model: "ui-test-fixture",
            locale: "en_US",
            segments: [
                TranscribedSegment(text: "This is fixture feedback for UI tests.", start: 0, end: audio.duration, alignment: .providerSegment),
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
