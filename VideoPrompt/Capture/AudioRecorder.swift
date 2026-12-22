import AVFAudio
import Foundation
import Observation
import os

nonisolated enum AudioRecordingError: LocalizedError, Equatable {
    case permissionDenied
    case inputUnavailable
    case couldNotStart
    case couldNotSave
    case notRecording

    var errorDescription: String? {
        switch self {
        case .permissionDenied: "VideoPrompt doesn’t have access to the microphone."
        case .inputUnavailable: "The selected microphone is unavailable."
        case .couldNotSave: "The recording couldn’t be saved."
        case .couldNotStart: "The microphone couldn’t start recording."
        case .notRecording: "No recording is in progress."
        }
    }

    var recoverySuggestion: String? {
        switch self {
        case .permissionDenied: "Allow VideoPrompt in System Settings › Privacy & Security › Microphone, then try again."
        case .inputUnavailable: "Reconnect it or choose another microphone in VideoPrompt Settings."
        case .couldNotSave: "Check the available disk space and try again."
        case .couldNotStart: "Check that a microphone is connected and not in use by another app."
        case .notRecording: nil
        }
    }
}

/// Records the microphone to a file. The recording's own clock is the feedback timeline's clock.
@MainActor
protocol AudioRecording: AnyObject {
    var onInterruption: ((AudioRecordingError) -> Void)? { get set }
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

/// Records 16 kHz mono 16-bit WAV, following the selected input for the entire take.
final class MicrophoneRecorder: AudioRecording {
    private let destination: URL?
    var onInterruption: ((AudioRecordingError) -> Void)?
    private let microphones: MicrophoneSettings
    private var file: MicrophoneFile?
    private var input: MicrophoneInput?
    private var monitor: Task<Void, Never>?
    private static let logger = Logger(subsystem: "app.amorfati.VideoPrompt", category: "Recording")

    init(destination: URL? = nil, microphones: MicrophoneSettings) {
        self.microphones = microphones
        self.destination = destination
    }

    isolated deinit { cancel() }

    func requestPermission() async -> Bool {
        switch AVAudioApplication.shared.recordPermission {
        case .granted: return true
        case .denied: return false
        default: return await AVAudioApplication.requestRecordPermission()
        }
    }

    func start() throws(AudioRecordingError) {
        microphones.refresh()
        guard let device = microphones.resolved else { throw .inputUnavailable }
        let url = destination ?? CaptureStorage.newAudioURL()
        do {
            let file = try MicrophoneFile(url: url)
            try connect(device, to: file)
            self.file = file
            monitor = Task { [weak self, microphones] in
                for await device in Observations({ microphones.resolved }) {
                    guard let self, !Task.isCancelled, self.file === file else { return }
                    guard let device else {
                        self.onInterruption?(.inputUnavailable)
                        return
                    }
                    guard device != self.input?.device else { continue }
                    do {
                        try self.connect(device, to: file)
                    } catch {
                        self.onInterruption?(.couldNotStart)
                        return
                    }
                }
            }
        } catch {
            Self.logger.error("Recorder failed to start: \((error as NSError).domain, privacy: .public) \((error as NSError).code, privacy: .public)")
            try? FileManager.default.removeItem(at: url)
            throw .couldNotStart
        }
    }

    private func connect(_ device: Microphone, to file: MicrophoneFile) throws {
        input = nil
        let next = try MicrophoneInput(device: device, file: file)
        try next.start()
        input = next
    }

    var activeDeviceUID: String? { input?.deviceUID }
    var currentTime: Double { file?.duration ?? 0 }
    var level: Double { file?.level ?? 0 }

    /// Maps average power to 0...1: −50 dB and below is silence, −5 dB and above is full.
    nonisolated static func level(decibels: Double) -> Double {
        guard decibels.isFinite else { return 0 }
        return min(1, max(0, (decibels + 50) / 45))
    }

    func stop() throws(AudioRecordingError) -> RecordedAudio {
        guard let file else { throw .notRecording }
        finish()
        guard !file.failed, file.duration > 0 else {
            try? FileManager.default.removeItem(at: file.url)
            throw .couldNotSave
        }
        return RecordedAudio(url: file.url, duration: file.duration)
    }

    private func finish() {
        monitor?.cancel()
        monitor = nil
        input = nil
        file?.close()
        file = nil
    }

    func cancel() {
        guard let file else { return }
        finish()
        try? FileManager.default.removeItem(at: file.url)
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
