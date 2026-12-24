import Foundation

/// Review.json includes the whole review. Each individual file is also readable as a
/// normal still-image FeedbackExport, with the review decision alongside it.
nonisolated struct BatchExport: Encodable, Sendable {
    let schemaVersion = 1
    let exportedAt: Date
    let recordings: [FeedbackExport.Recording]
    let images: [Item]

    struct Item: Encodable, Sendable {
        let feedbackFile: String
        let approved: Bool
        let excluded: Bool
        var feedback: FeedbackExport

        private enum Keys: CodingKey { case feedbackFile, approved, excluded }

        func encode(to encoder: Encoder) throws {
            try feedback.encode(to: encoder)
            var fields = encoder.container(keyedBy: Keys.self)
            try fields.encode(feedbackFile, forKey: .feedbackFile)
            try fields.encode(approved, forKey: .approved)
            try fields.encode(excluded, forKey: .excluded)
        }
    }

    private static let position = FeedbackExport.SourcePosition(seconds: 0, timestamp: Timecode.string(for: 0), frame: 1)

    private static func span(_ start: Double, _ end: Double) -> FeedbackExport.SourceSpan {
        .init(audioStartSeconds: (start * 1000).rounded() / 1000, audioEndSeconds: (end * 1000).rounded() / 1000,
              start: position, end: position)
    }

    init(snapshot: BatchSnapshot, exportedAt: Date = .now) throws {
        self.exportedAt = exportedAt
        let takes = snapshot.progress.takes
        let recordings = try takes.map { take in
            guard let duration = take.duration, let output = snapshot.transcripts[take.id] else {
                throw BatchError.pendingTranscription
            }
            return FeedbackExport.Recording(startedAt: take.startedAt, durationSeconds: duration,
                                            locale: output.locale, transcriber: output.transcriber)
        }
        self.recordings = recordings
        let recording = FeedbackExport.Recording(
            startedAt: recordings.first?.startedAt ?? exportedAt,
            durationSeconds: recordings.reduce(0) { $0 + $1.durationSeconds },
            locale: Set(recordings.map(\.locale)).count == 1 ? recordings.first?.locale : nil,
            transcriber: Set(recordings.map(\.transcriber)).count == 1 ? recordings.first?.transcriber : nil
        )
        let generator = FeedbackExportBuilder.defaultGenerator
        var items = try snapshot.images.enumerated().map { index, saved in
            try Task.checkCancellation()
            // Refresh even unvisited images. Keep feedback exportable if the original is offline.
            let image = autoreleasepool { (try? BatchImage(url: saved.url)) ?? saved }
            let source = FeedbackExport.Source(
                mediaType: "image", fileName: image.name, path: image.url.path(percentEncoded: false),
                durationSeconds: 0, duration: Self.position.timestamp, frameCount: 1, width: image.width, height: image.height
            )
            let name = image.url.deletingPathExtension().lastPathComponent.prefix(40)
            return Item(
                feedbackFile: String(format: "%03d", index + 1) + " \(name) Feedback.json",
                approved: snapshot.progress.approved.contains(index),
                excluded: snapshot.progress.excluded.contains(index),
                feedback: FeedbackExport(
                    schemaVersion: FeedbackExport.currentSchemaVersion, generator: generator, exportedAt: exportedAt,
                    notes: [
                        "Excluded images should be left out of the library. Exclusion and approval override earlier feedback.",
                        "Audio time runs across the batch, excluding pauses. Navigation lists visits to this image.",
                        "Each word belongs to the image selected at its midpoint. Marks use the image at mouse-down.",
                        "Marks use coordinates from 0 to 1 relative to the oriented image, starting at top left."
                    ],
                    source: source, recording: recording, transcript: [], marks: [], navigation: []
                )
            )
        }

        var offset = 0.0
        for (take, info) in zip(takes, recordings) {
            let duration = info.durationSeconds
            let visits = take.visits
            for (i, visit) in visits.enumerated() {
                let end = i + 1 < visits.count ? visits[i + 1].time : duration
                items[visit.image].feedback.navigation.append(Self.span(offset + min(visit.time, duration), offset + min(end, duration)))
            }
            for entry in take.marks {
                var mark = entry.mark
                mark.anchor.recordingTime += offset
                let index = items[entry.image].feedback.marks.count
                items[entry.image].feedback.marks.append(FeedbackExportBuilder.exportMark(mark, index: index, position: Self.position))
            }
            for segment in snapshot.transcripts[take.id]?.segments ?? [] {
                for part in take.split(segment, offset: offset) {
                    let index = items[part.image].feedback.transcript.count
                    let span = Self.span(part.segment.start, part.segment.end)
                    items[part.image].feedback.transcript.append(
                        FeedbackExportBuilder.exportSegment(part.segment, index: index, spans: [span])
                    )
                    if part.uncertain {
                        items[part.image].feedback.notes.append(
                            "Segment \(index) spans multiple images without word timings. Its midpoint was on this image. Verify the assignment."
                        )
                    }
                }
            }
            offset += duration
        }
        images = items
    }

    /// Stage the files together so an interrupted export never looks like a finished batch.
    @concurrent
    static func write(_ snapshot: BatchSnapshot, in directory: URL) async throws -> URL {
        let export = try Self(snapshot: snapshot)
        let manager = FileManager.default
        let staging = directory.appending(path: ".\(UUID()).tmp", directoryHint: .isDirectory)
        try manager.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: staging) }
        let encoder = FeedbackExport.encoder()
        try encoder.encode(export).write(to: staging.appending(path: "Review.json"))
        for item in export.images {
            try Task.checkCancellation()
            try encoder.encode(item).write(to: staging.appending(component: item.feedbackFile))
        }
        var number = 1
        while true {
            try Task.checkCancellation()
            let name = number == 1 ? "Image Batch Feedback" : "Image Batch Feedback \(number)"
            let target = directory.appending(path: name, directoryHint: .isDirectory)
            do {
                try manager.moveItem(at: staging, to: target)
                return target
            } catch CocoaError.fileWriteFileExists {
                number += 1
            }
        }
    }
}

nonisolated private extension BatchProgress.Take {
    /// Search the visit starts, treating a word exactly on a boundary as part of the new visit.
    func visit(at time: Double) -> Int {
        var low = 0
        var high = visits.count
        while low + 1 < high {
            let mid = (low + high) / 2
            if visits[mid].time <= time { low = mid } else { high = mid }
        }
        return low
    }

    func split(_ segment: TranscribedSegment, offset: Double) -> [(image: Int, segment: TranscribedSegment, uncertain: Bool)] {
        guard !segment.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        if segment.words.isEmpty {
            let i = visit(at: (segment.start + segment.end) / 2)
            let uncertain = visit(at: segment.start) != visit(at: segment.end.nextDown)
            return [(visits[i].image, TranscribedSegment(text: segment.text, start: offset + segment.start,
                                                          end: offset + segment.end), uncertain)]
        }
        var groups: [(visit: Int, words: [TranscribedWord])] = []
        for var word in segment.words {
            let i = visit(at: (word.start + word.end) / 2)
            if groups.last?.visit != i { groups.append((i, [])) }
            word.start += offset
            word.end += offset
            groups[groups.count - 1].words.append(word)
        }
        return groups.compactMap { i, words in
            guard let first = words.first, let last = words.last else { return nil }
            let text = groups.count == 1 ? segment.text : words.map(\.text).joined(separator: " ")
            return (visits[i].image, TranscribedSegment(text: text, start: first.start, end: last.end, words: words), false)
        }
    }
}

nonisolated enum BatchError: LocalizedError {
    case pendingTranscription

    var errorDescription: String? { "Some recordings still need to be transcribed." }
}
