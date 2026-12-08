import AVFoundation
import Foundation
import Observation
import os

/// The playback position at one moment, as seen by the person.
nonisolated struct PlaybackSnapshot: Sendable, Equatable {
    var time: Double
    var rate: Double
}

nonisolated enum FrameIndexState: Sendable, Equatable {
    case indexing
    case ready(FrameIndex)
    case failed(String)
}

/// Owns the player for one video window: transport, seeking, frame stepping, and frame indexing.
@Observable
final class PlaybackController {
    let source: VideoSource
    let player: AVPlayer

    /// The time shown in the UI. Updated by the periodic observer and immediately on seeks.
    private(set) var currentTime: Double = 0
    private(set) var isPlaying = false
    private(set) var isScrubbing = false
    private(set) var frameIndexState: FrameIndexState = .indexing

    /// Called whenever the person changes the playback position or state.
    @ObservationIgnored var onPositionChange: ((PlaybackSnapshot) -> Void)?

    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var indexTask: Task<FrameIndex?, Never>?
    @ObservationIgnored private var endObserverTask: Task<Void, Never>?
    @ObservationIgnored private var seekTarget: CMTime?
    @ObservationIgnored private var queuedSeek: CMTime?
    @ObservationIgnored private var wasPlayingBeforeScrub = false

    private static let logger = Logger(subsystem: "app.amorfati.VideoPrompt", category: "Playback")

    init(source: VideoSource, frameIndexBuilder: @escaping @Sendable (URL) async throws -> FrameIndex = FrameIndexer.buildIndex(for:)) {
        self.source = source
        let player = AVPlayer(url: source.url)
        player.actionAtItemEnd = .pause
        self.player = player

        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 30),
            queue: .main
        ) { [weak self] time in
            MainActor.assumeIsolated {
                self?.playerTimeDidChange(time)
            }
        }

        // The periodic observer doesn't fire again once the item stops at its end.
        let item = player.currentItem
        endObserverTask = Task { [weak self] in
            for await _ in NotificationCenter.default.notifications(named: AVPlayerItem.didPlayToEndTimeNotification, object: item) {
                self?.playbackDidReachEnd()
            }
        }

        let url = source.url
        indexTask = Task { [weak self] in
            do {
                let index = try await frameIndexBuilder(url)
                self?.frameIndexState = .ready(index)
                return index
            } catch is CancellationError {
                return nil
            } catch {
                Self.logger.error("Frame indexing failed: \((error as NSError).domain, privacy: .public) \((error as NSError).code, privacy: .public)")
                self?.frameIndexState = .failed(error.localizedDescription)
                return nil
            }
        }
    }

    isolated deinit {
        invalidate()
    }

    /// Stops playback and releases observers. Safe to call more than once.
    func invalidate() {
        indexTask?.cancel()
        indexTask = nil
        endObserverTask?.cancel()
        endObserverTask = nil
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
        player.pause()
        onPositionChange = nil
    }

    // MARK: Derived state

    var duration: Double { source.metadata.duration }

    var frameIndex: FrameIndex? {
        if case .ready(let index) = frameIndexState { index } else { nil }
    }

    var frameCount: Int? { frameIndex?.frameCount }

    /// The one-based frame number on screen, once the index is ready.
    var currentFrameNumber: Int? {
        frameIndex.map { $0.frameIndex(at: currentTime) + 1 }
    }

    /// The exact source position at this instant, including seeks that are still in flight.
    var position: Double {
        if let seekTarget { return seekTarget.seconds }
        if isPlaying { return clamp(player.currentTime().seconds) }
        return currentTime
    }

    func snapshot() -> PlaybackSnapshot {
        PlaybackSnapshot(time: position, rate: isPlaying ? Double(player.rate == 0 ? 1 : player.rate) : 0)
    }

    /// Waits for frame indexing to finish. Returns `nil` if indexing failed.
    func waitForFrameIndex() async -> FrameIndex? {
        if let frameIndex { return frameIndex }
        return await indexTask?.value
    }

    // MARK: Transport

    func togglePlayPause() {
        isPlaying ? pause() : play()
    }

    func play() {
        guard !isPlaying else { return }
        if position >= duration - 0.001 {
            seek(toTime: .zero, notify: false)
        }
        player.play()
        isPlaying = true
        notify()
    }

    func pause() {
        guard isPlaying else { return }
        player.pause()
        isPlaying = false
        currentTime = clamp(player.currentTime().seconds)
        notify()
    }

    /// Moves by whole frames. Pauses playback first, like QuickTime Player.
    func stepFrame(by delta: Int) {
        if isPlaying {
            player.pause()
            isPlaying = false
            currentTime = clamp(player.currentTime().seconds)
        }
        if let frameIndex {
            let current = frameIndex.frameIndex(at: position)
            let target = min(max(current + delta, 0), frameIndex.frameCount - 1)
            seek(toTime: frameIndex.presentationTime(ofFrame: target), notify: true)
        } else {
            player.currentItem?.step(byCount: delta)
            currentTime = clamp(player.currentTime().seconds)
            notify()
        }
    }

    func seek(to seconds: Double) {
        seek(toTime: CMTime(seconds: clamp(seconds), preferredTimescale: 600_000), notify: true)
    }

    func goToBeginning() {
        if isPlaying {
            player.pause()
            isPlaying = false
        }
        let start = frameIndex?.presentationTime(ofFrame: 0) ?? .zero
        seek(toTime: start, notify: true)
    }

    // MARK: Scrubbing

    func beginScrubbing() {
        guard !isScrubbing else { return }
        wasPlayingBeforeScrub = isPlaying
        if isPlaying { pause() }
        isScrubbing = true
    }

    /// Moves the picture while the scrubber is dragged. Intermediate positions aren't reported.
    func scrub(to seconds: Double) {
        seek(toTime: CMTime(seconds: clamp(seconds), preferredTimescale: 600_000), notify: false)
    }

    func endScrubbing() {
        guard isScrubbing else { return }
        isScrubbing = false
        notify()
        if wasPlayingBeforeScrub { play() }
    }

    // MARK: Private

    private func seek(toTime target: CMTime, notify shouldNotify: Bool) {
        currentTime = clamp(target.seconds)
        if seekTarget != nil {
            queuedSeek = target
            seekTarget = target
        } else {
            seekTarget = target
            Task { await runSeeks(startingAt: target) }
        }
        if shouldNotify { notify() }
    }

    /// Performs exact seeks one at a time, skipping to the newest request when several arrive.
    private func runSeeks(startingAt first: CMTime) async {
        var next: CMTime? = first
        while let target = next {
            _ = await player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
            next = queuedSeek
            queuedSeek = nil
        }
        seekTarget = nil
        if !isPlaying {
            currentTime = clamp(player.currentTime().seconds)
        }
    }

    private func playbackDidReachEnd() {
        guard isPlaying, !isScrubbing else { return }
        isPlaying = false
        currentTime = clamp(player.currentTime().seconds)
        notify()
    }

    private func playerTimeDidChange(_ time: CMTime) {
        let playerIsRunning = player.rate != 0
        if seekTarget == nil {
            currentTime = clamp(time.seconds)
        }
        if isPlaying && !playerIsRunning && !isScrubbing {
            // Playback stopped on its own, usually at the end of the video.
            isPlaying = false
            notify()
        }
    }

    private func notify() {
        onPositionChange?(snapshot())
    }

    private func clamp(_ seconds: Double) -> Double {
        guard seconds.isFinite else { return 0 }
        return min(max(seconds, 0), duration)
    }
}
