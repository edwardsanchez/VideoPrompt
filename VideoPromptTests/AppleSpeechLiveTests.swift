import AVFAudio
import Foundation
import Speech
import Testing
@testable import VideoPrompt

/// Runs the real on-device `SpeechAnalyzer` path on synthesized speech.
/// Runs when the English speech model is already installed, or when `VIDEOPROMPT_LIVE_SPEECH=1`
/// (pass `TEST_RUNNER_VIDEOPROMPT_LIVE_SPEECH=1` to xcodebuild) allows the service to install it.
@Suite("Apple Speech (live, on device)")
struct AppleSpeechLiveTests {
    static var englishAssetsInstalled: Bool {
        get async {
            guard SpeechTranscriber.isAvailable,
                  let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en-US"))
            else { return false }
            let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange])
            return await AssetInventory.status(forModules: [transcriber]) == .installed
        }
    }

    @Test("Transcribes synthesized speech with timed segments")
    func transcribesSynthesizedSpeech() async throws {
        let mayInstall = ProcessInfo.processInfo.environment["VIDEOPROMPT_LIVE_SPEECH"] == "1"
        guard await Self.englishAssetsInstalled || mayInstall else {
            print("Skipping live Apple Speech test: English speech assets aren't installed.")
            return
        }
        let directory = FileManager.default.temporaryDirectory.appending(path: "AppleSpeechLive-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "speech.caf")
        let duration = try await SpeechFixture.synthesize(
            "The save button is in the wrong place. Move it to the top right corner.",
            to: url
        )

        let service = AppleSpeechTranscriptionService(locale: Locale(identifier: "en-US"))
        let output = try await service.transcribe(RecordedAudio(url: url, duration: duration))

        let text = output.segments.map(\.text).joined(separator: " ").lowercased()
        #expect(output.provider == .appleSpeech)
        #expect(text.contains("save button"))
        #expect(text.contains("top right"))
        #expect(output.segments.allSatisfy { $0.alignment == .providerSegment })
        #expect(output.segments.allSatisfy { $0.start >= 0 && $0.end <= duration + 0.5 && $0.start <= $0.end })
        #expect(output.segments == output.segments.sorted { $0.start < $1.start })
    }
}

enum SpeechFixture {
    /// Writes `text` spoken by the system voice to `url` and returns its duration.
    @MainActor
    static func synthesize(_ text: String, to url: URL) async throws -> Double {
        let synthesizer = AVSpeechSynthesizer()
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: "en-US")
        var file: AVAudioFile?
        var writeError: (any Error)?
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            var finished = false
            synthesizer.write(utterance) { buffer in
                guard let pcm = buffer as? AVAudioPCMBuffer else { return }
                if pcm.frameLength == 0 {
                    if !finished {
                        finished = true
                        continuation.resume()
                    }
                    return
                }
                do {
                    if file == nil {
                        file = try AVAudioFile(forWriting: url, settings: pcm.format.settings, commonFormat: pcm.format.commonFormat, interleaved: pcm.format.isInterleaved)
                    }
                    try file?.write(from: pcm)
                } catch {
                    writeError = error
                }
            }
        }
        if let writeError { throw writeError }
        let written = try #require(file)
        return Double(written.length) / written.fileFormat.sampleRate
    }
}
