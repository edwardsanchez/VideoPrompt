import Foundation

/// One uninterrupted stretch of recording, and its transcript once it's ready.
nonisolated struct CapturedTake: Sendable, Equatable {
    var audio: RecordedAudio
    /// Timed from the start of this take.
    var transcript: TranscriptionOutput?
}

/// Everything captured during one review. The timeline and marks use a clock that runs across
/// all takes, excluding pauses.
nonisolated struct CompletedCapture: Sendable, Equatable {
    var startedAt: Date
    var takes: [CapturedTake]
    var timeline: SourceTimeline
    var marks: [Mark]

    var duration: Double { takes.reduce(0) { $0 + $1.audio.duration } }

    /// Every take's segments on the review's clock.
    var segments: [TranscribedSegment] {
        var offset = 0.0
        return takes.flatMap { take in
            let start = offset
            offset += take.audio.duration
            // An engine can time the last word slightly past the audio. Keep it out of the next take.
            func shift(_ time: Double) -> Double { start + min(time, take.audio.duration) }
            return (take.transcript?.segments ?? []).map { segment in
                TranscribedSegment(
                    text: segment.text, start: shift(segment.start), end: shift(segment.end),
                    words: segment.words.map {
                        TranscribedWord(text: $0.text, start: shift($0.start), end: shift($0.end), confidence: $0.confidence)
                    }
                )
            }
        }
    }
}

/// Builds the export from a capture and the source's frame index.
nonisolated enum FeedbackExportBuilder {
    static func build(
        source: VideoSource,
        capture: CompletedCapture,
        frameIndex: FrameIndex?,
        exportedAt: Date = .now,
        generator: String = FeedbackExportBuilder.defaultGenerator
    ) -> FeedbackExport {
        func position(_ seconds: Double) -> FeedbackExport.SourcePosition {
            FeedbackExport.SourcePosition(
                seconds: round(seconds, places: 6),
                timestamp: Timecode.string(for: seconds),
                frame: source.isStillImage ? 1 : frameIndex.map { $0.frameIndex(at: seconds) + 1 }
            )
        }

        func span(_ span: SourceSpan) -> FeedbackExport.SourceSpan {
            FeedbackExport.SourceSpan(
                audioStartSeconds: round(span.recordingStart, places: 3),
                audioEndSeconds: round(span.recordingEnd, places: 3),
                start: position(span.sourceStart),
                end: position(span.sourceEnd)
            )
        }

        let segments = capture.segments
            .filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .sorted { ($0.start, $0.end) < ($1.start, $1.end) }
            .enumerated()
            .map { offset, segment in
                exportSegment(segment, index: offset, spans: capture.timeline.spans(from: segment.start, to: segment.end).map(span))
            }

        let marks = capture.marks
            .sorted { $0.anchor.recordingTime < $1.anchor.recordingTime }
            .enumerated()
            .map { offset, mark in
                exportMark(mark, index: offset, position: position(mark.anchor.sourceTime))
            }

        let locales = Set(capture.takes.map(\.transcript?.locale))
        let transcribers = Set(capture.takes.map(\.transcript?.transcriber))

        return FeedbackExport(
            schemaVersion: FeedbackExport.currentSchemaVersion,
            generator: generator,
            exportedAt: exportedAt,
            notes: [
                "audio*Seconds values are elapsed time in the feedback recording, not source video time.",
                source.isStillImage ? "The source is a static image; every source position is frame 1 at time zero." : "Source positions give the source video time, an HH:MM:SS.mmm timestamp, and a one-based frame number in presentation order.",
                "sourceSpans list every source location visited while a segment was spoken, in the order visited. A span whose start and end match means playback was paused there.",
                "navigation lists the same kind of spans for the whole recording, including silences, so it shows what was watched, stepped or scrubbed before something was said.",
                "words time each spoken word in recording time. confidence, from 0 to 1, is the speech engine's certainty; treat low-confidence words, especially negations, as possibly misheard.",
                "Mark coordinates are normalized to the visible source image: x and y run from 0 to 1 with the origin at the top left.",
                source.isStillImage ? "Draw the marks directly on the original image (respecting its EXIF orientation). The videoprompt-feedback agent skill does this for you, if you have it." : "To see what a mark points at, take the frame at its source.seconds from the video and draw the mark on it. The videoprompt-feedback agent skill does this for every referenced frame, if you have it.",
            ] + (capture.takes.count > 1 ? ["The recording was paused and resumed. Audio times run across all \(capture.takes.count) takes, excluding the pauses."] : []),
            source: FeedbackExport.Source(
                mediaType: source.displayKind,
                fileName: source.fileName,
                path: source.url.path(percentEncoded: false),
                durationSeconds: round(source.metadata.duration, places: 6),
                duration: Timecode.string(for: source.metadata.duration),
                frameCount: source.isStillImage ? 1 : frameIndex?.frameCount,
                width: Int(source.metadata.presentationSize.width.rounded()),
                height: Int(source.metadata.presentationSize.height.rounded())
            ),
            recording: FeedbackExport.Recording(
                startedAt: capture.startedAt,
                durationSeconds: round(capture.duration, places: 3),
                locale: locales.count == 1 ? capture.takes.first?.transcript?.locale : nil,
                transcriber: transcribers.count == 1 ? capture.takes.first?.transcript?.transcriber : nil
            ),
            transcript: segments,
            marks: marks,
            navigation: capture.timeline.spans(from: 0, to: capture.duration).map(span)
        )
    }

    static func exportSegment(
        _ segment: TranscribedSegment, index offset: Int, spans: [FeedbackExport.SourceSpan]
    ) -> FeedbackExport.TranscriptSegment {
        FeedbackExport.TranscriptSegment(
            index: offset,
            text: segment.text.trimmingCharacters(in: .whitespacesAndNewlines),
            audioStartSeconds: round(segment.start, places: 3),
            audioEndSeconds: round(segment.end, places: 3),
            sourceSpans: spans,
            words: segment.words.map { word in
                FeedbackExport.Word(
                    text: word.text,
                    audioStartSeconds: round(word.start, places: 3),
                    audioEndSeconds: round(word.end, places: 3),
                    confidence: word.confidence.map { round($0, places: 3) }
                )
            }
        )
    }

    static func exportMark(_ mark: Mark, index offset: Int, position: FeedbackExport.SourcePosition) -> FeedbackExport.Mark {
        var exported = FeedbackExport.Mark(
            index: offset,
            kind: mark.shape.kind,
            audioTimeSeconds: round(mark.anchor.recordingTime, places: 3),
            source: position
        )
        switch mark.shape {
        case .point(let point):
            exported.point = exportPoint(point)
        case .rectangle(let rect):
            exported.rectangle = FeedbackExport.Rectangle(
                x: round(rect.x, places: 4),
                y: round(rect.y, places: 4),
                width: round(rect.width, places: 4),
                height: round(rect.height, places: 4)
            )
        }
        return exported
    }

    static var defaultGenerator: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        return "VideoPrompt \(version)"
    }

    /// A filename like `Demo Feedback.json` for `Demo.mov`. Saving adds a number if asked to keep both.
    static func defaultFilename(for source: VideoSource) -> String {
        "\(source.url.deletingPathExtension().lastPathComponent) Feedback.json"
    }

    private static func exportPoint(_ point: NormalizedPoint) -> FeedbackExport.Point {
        FeedbackExport.Point(x: round(point.x, places: 4), y: round(point.y, places: 4))
    }

    private static func round(_ value: Double, places: Int) -> Double {
        let scale = pow(10, Double(places))
        return (value * scale).rounded() / scale
    }
}
