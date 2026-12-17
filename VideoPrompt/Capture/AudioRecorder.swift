import AVFAudio
import Foundation
import os

nonisolated enum AudioRecordingError: LocalizedError, Equatable {
    case permissionDenied
    case couldNotStart
    case notRecording

    var errorDescription: String? {
        switch self {
        case .permissionDenied: "VideoPrompt doesn’t have access to the microphone."
        case .couldNotStart: "The microphone couldn’t start recording."
        case .notRecording: "No recording is in progress."
        }
    }

    var recoverySuggestion: String? {
        switch self {
        case .permissionDenied: "Allow VideoPrompt in System Settings › Privacy & Security › Microphone, then try again."
        case .couldNotStart: "Check that a microphone is connected and not in use by another app."
        case .notRecording: nil
        }
    }
}

/// Records the microphone to a file. The recording's own clock is the feedback timeline's clock.
@MainActor
protocol AudioRecording: AnyObject {
    /// Asks for microphone access if needed. Returns whether recording is allowed.
    func requestPermission() async -> Bool
    func start() throws(AudioRecordingError)
    /// Seconds of audio recorded so far.
    var currentTime: Double { get }
    /// How loud the microphone is right now, from 0 (silent) to 1.
    var level: Double { get }
    func stop() throws(AudioRecordingError) -> RecordedAudio
    /// Stops without keeping the audio.
    func cancel()
}

/// Microphone capture with `AVAudioRecorder`: 16 kHz mono 16-bit WAV.
final class MicrophoneRecorder: AudioRecording {
    private let destination: URL?
    private var recorder: AVAudioRecorder?
    private var fileURL: URL?
    private static let logger = Logger(subsystem: "app.amorfati.VideoPrompt", category: "Recording")

    init(destination: URL? = nil) {
        self.destination = destination
    }

    static let settings: [String: Any] = [
        AVFormatIDKey: kAudioFormatLinearPCM,
        AVSampleRateKey: 16_000,
        AVNumberOfChannelsKey: 1,
        AVLinearPCMBitDepthKey: 16,
        AVLinearPCMIsFloatKey: false,
        AVLinearPCMIsBigEndianKey: false,
    ]

    func requestPermission() async -> Bool {
        switch AVAudioApplication.shared.recordPermission {
        case .granted: return true
        case .denied: return false
        default: return await AVAudioApplication.requestRecordPermission()
        }
    }

    func start() throws(AudioRecordingError) {
        let url = destination ?? CaptureStorage.newAudioURL()
        do {
            let recorder = try AVAudioRecorder(url: url, settings: Self.settings)
            recorder.isMeteringEnabled = true
            guard recorder.prepareToRecord(), recorder.record() else {
                throw AudioRecordingError.couldNotStart
            }
            self.recorder = recorder
            fileURL = url
        } catch {
            Self.logger.error("Recorder failed to start: \((error as NSError).domain, privacy: .public) \((error as NSError).code, privacy: .public)")
            try? FileManager.default.removeItem(at: url)
            throw .couldNotStart
        }
    }

    var currentTime: Double { recorder?.currentTime ?? 0 }

    var level: Double {
        guard let recorder else { return 0 }
        recorder.updateMeters()
        return Self.level(decibels: Double(recorder.averagePower(forChannel: 0)))
    }

    /// Maps average power to 0...1: −50 dB and below is silence, −5 dB and above is full.
    nonisolated static func level(decibels: Double) -> Double {
        guard decibels.isFinite else { return 0 }
        return min(1, max(0, (decibels + 50) / 45))
    }

    func stop() throws(AudioRecordingError) -> RecordedAudio {
        guard let recorder, let fileURL else { throw .notRecording }
        let elapsed = recorder.currentTime
        recorder.stop()
        self.recorder = nil
        self.fileURL = nil
        let duration = (try? AVAudioFile(forReading: fileURL)).map { Double($0.length) / $0.fileFormat.sampleRate } ?? elapsed
        return RecordedAudio(url: fileURL, duration: duration)
    }

    func cancel() {
        recorder?.stop()
        recorder?.deleteRecording()
        recorder = nil
        fileURL = nil
    }
}

/// Temporary app-owned storage for recorded audio until a capture is saved or discarded.
nonisolated enum CaptureStorage {
    static var directory: URL {
        FileManager.default.temporaryDirectory.appending(path: "Feedback Audio", directoryHint: .isDirectory)
    }

    static func newAudioURL() -> URL {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appending(path: "\(UUID().uuidString).wav")
    }

    static func remove(_ audio: RecordedAudio) {
        try? FileManager.default.removeItem(at: audio.url)
    }
}
