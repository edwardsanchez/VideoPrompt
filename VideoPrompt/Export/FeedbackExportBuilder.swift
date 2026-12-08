import Foundation

/// Everything captured during one feedback recording, independent of transcription.
nonisolated struct CompletedCapture: Sendable, Equatable {
    var id = UUID()
    var startedAt: Date
    var audio: RecordedAudio
    var timeline: SourceTimeline
    var marks: [Mark]
}

/// Builds the export from a capture, its transcript, and the source's frame index.
nonisolated enum FeedbackExportBuilder {
    static func build(
        source: VideoSource,
        capture: CompletedCapture,
        transcription: TranscriptionOutput,
        frameIndex: FrameIndex?,
        exportedAt: Date = .now,
        generator: String = FeedbackExportBuilder.defaultGenerator
    ) -> FeedbackExport {
        func position(_ seconds: Double) -> FeedbackExport.SourcePosition {
            FeedbackExport.SourcePosition(
                seconds: round(seconds, places: 6),
                timestamp: Timecode.string(for: seconds),
                frame: frameIndex.map { $0.frameIndex(at: seconds) + 1 }
            )
        }

        let segments = transcription.segments
            .filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .sorted { ($0.start, $0.end) < ($1.start, $1.end) }
            .enumerated()
            .map { offset, segment in
                FeedbackExport.TranscriptSegment(
                    index: offset,
                    text: segment.text.trimmingCharacters(in: .whitespacesAndNewlines),
                    audioStartSeconds: round(segment.start, places: 3),
                    audioEndSeconds: round(segment.end, places: 3),
                    alignment: segment.alignment.rawValue,
                    sourceSpans: capture.timeline.spans(from: segment.start, to: segment.end).map { span in
                        FeedbackExport.SourceSpan(
                            audioStartSeconds: round(span.recordingStart, places: 3),
                            audioEndSeconds: round(span.recordingEnd, places: 3),
                            start: position(span.sourceStart),
                            end: position(span.sourceEnd)
                        )
                    }
                )
            }

        let marks = capture.marks
            .sorted { $0.anchor.recordingTime < $1.anchor.recordingTime }
            .enumerated()
            .map { offset, mark in
                var exported = FeedbackExport.Mark(
                    index: offset,
                    kind: mark.shape.tool.rawValue,
                    audioTimeSeconds: round(mark.anchor.recordingTime, places: 3),
                    source: position(mark.anchor.sourceTime)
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
                case .arrow(let origin, let destination):
                    exported.arrow = FeedbackExport.Arrow(origin: exportPoint(origin), destination: exportPoint(destination))
                }
                return exported
            }

        let alignments = Set(transcription.segments.map(\.alignment))
        let alignment = alignments.count == 1 ? alignments.first!.rawValue
            : alignments.isEmpty ? defaultAlignment(for: transcription.provider).rawValue
            : "mixed"

        return FeedbackExport(
            schemaVersion: FeedbackExport.currentSchemaVersion,
            generator: generator,
            exportedAt: exportedAt,
            notes: [
                "audio*Seconds values are elapsed time in the feedback recording, not source video time.",
                "Source positions give the source video time, an HH:MM:SS.mmm timestamp, and a one-based frame number in presentation order.",
                "sourceSpans list every source location visited while a segment was spoken, in the order visited. A span whose start and end match means playback was paused there.",
                "Mark coordinates are normalized to the visible video image: x and y run from 0 to 1 with the origin at the top left.",
                "Arrow marks point from origin to destination.",
            ],
            source: FeedbackExport.Source(
                fileName: source.fileName,
                path: source.url.path(percentEncoded: false),
                durationSeconds: round(source.metadata.duration, places: 6),
                duration: Timecode.string(for: source.metadata.duration),
                frameCount: frameIndex?.frameCount,
                width: Int(source.metadata.presentationSize.width.rounded()),
                height: Int(source.metadata.presentationSize.height.rounded())
            ),
            recording: FeedbackExport.Recording(
                startedAt: capture.startedAt,
                durationSeconds: round(capture.audio.duration, places: 3),
                transcriptionProvider: transcription.provider.rawValue,
                transcriptionModel: transcription.model,
                locale: transcription.locale,
                alignment: alignment
            ),
            transcript: segments,
            marks: marks
        )
    }

    static var defaultGenerator: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        return "VideoPrompt \(version)"
    }

    /// A filename like `Demo Feedback 2026-12-07 at 14.32.05.json`.
    static func defaultFilename(for source: VideoSource, startedAt: Date) -> String {
        let base = source.url.deletingPathExtension().lastPathComponent
        let stamp = startedAt.formatted(
            .verbatim("\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) at \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)).\(minute: .twoDigits).\(second: .twoDigits)",
                      timeZone: .current, calendar: Calendar(identifier: .gregorian))
        )
        return "\(base) Feedback \(stamp).json"
    }

    private static func defaultAlignment(for provider: TranscriptionProviderKind) -> TranscriptAlignment {
        provider == .openAI ? .appChunk : .providerSegment
    }

    private static func exportPoint(_ point: NormalizedPoint) -> FeedbackExport.Point {
        FeedbackExport.Point(x: round(point.x, places: 4), y: round(point.y, places: 4))
    }

    private static func round(_ value: Double, places: Int) -> Double {
        let scale = pow(10, Double(places))
        return (value * scale).rounded() / scale
    }
}
