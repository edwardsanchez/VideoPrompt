import Foundation

/// Text someone typed, stamped with how much of the review had been recorded at the last edit.
/// Sharing the recording's clock shows whether it came before or after something they said.
nonisolated struct TypedNote: Codable, Equatable, Sendable {
    var text: String
    var audioTime: Double

    var isBlank: Bool { text.allSatisfy(\.isWhitespace) }
}

/// Indices refer to the immutable, ordered image list in the batch document.
nonisolated struct BatchProgress: Codable, Equatable, Sendable {
    var selection = 0
    var approved: Set<Int> = []
    var excluded: Set<Int> = []
    var takes: [Take] = []
    /// Notes about a whole image.
    var imageNotes: [Int: TypedNote] = [:]
    /// Marks made while the microphone was off.
    var placedMarks: [PlacedMark] = []
    /// When the first typed note or mark was added.
    var startedAt: Date?

    init() {}

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        selection = try fields.decode(Int.self, forKey: .selection)
        approved = try fields.decode(Set<Int>.self, forKey: .approved)
        excluded = try fields.decodeIfPresent(Set<Int>.self, forKey: .excluded) ?? []
        takes = try fields.decode([Take].self, forKey: .takes)
        imageNotes = try fields.decodeIfPresent([Int: TypedNote].self, forKey: .imageNotes) ?? [:]
        placedMarks = try fields.decodeIfPresent([PlacedMark].self, forKey: .placedMarks) ?? []
        startedAt = try fields.decodeIfPresent(Date.self, forKey: .startedAt)
    }

    struct Take: Codable, Equatable, Sendable, Identifiable {
        let id: UUID
        let startedAt: Date
        var visits: [Visit]
        var marks: [ImageMark] = []
        /// Nil only while the microphone is live. Each take has its own audio clock.
        var duration: Double?
    }

    struct Visit: Codable, Equatable, Sendable {
        let image: Int
        let time: Double
    }

    struct ImageMark: Codable, Equatable, Sendable {
        let image: Int
        let mark: Mark
        var note: TypedNote?
    }

    struct PlacedMark: Codable, Equatable, Sendable {
        var entry: ImageMark
        /// How many takes existed when the mark was placed. A pause ends one take at the same
        /// audio time the next begins, so times alone can't order the marks around it.
        let afterTake: Int

        var isBlank: Bool { entry.note?.isBlank ?? true }
    }

    struct OrderedMark: Equatable, Sendable {
        let entry: ImageMark
        /// The take it was made in, or nil if the microphone was off.
        let take: Int?
    }

    /// Every mark in the order it was made.
    var orderedMarks: [OrderedMark] {
        var result: [OrderedMark] = []
        var placed = placedMarks[...]
        for (index, take) in takes.enumerated() {
            while let next = placed.first, next.afterTake <= index {
                result.append(.init(entry: next.entry, take: nil))
                placed.removeFirst()
            }
            result += take.marks.map { .init(entry: $0, take: index) }
        }
        return result + placed.map { .init(entry: $0.entry, take: nil) }
    }

    /// Drops a take whose audio couldn't be saved. What was typed on its marks stays, as if the
    /// microphone had been off, and no note keeps a time from the lost audio.
    mutating func dropLastTake() {
        guard let take = takes.popLast() else { return }
        placedMarks += take.marks.filter { $0.note?.isBlank == false }.map { PlacedMark(entry: $0, afterTake: takes.count) }
        let end = takes.reduce(0) { $0 + ($1.duration ?? 0) }
        func clamp(_ note: inout TypedNote?) {
            guard let time = note?.audioTime else { return }
            note?.audioTime = min(time, end)
        }
        for index in placedMarks.indices { clamp(&placedMarks[index].entry.note) }
        for index in imageNotes.keys { clamp(&imageNotes[index]) }
        for take in takes.indices {
            for mark in takes[take].marks.indices { clamp(&takes[take].marks[mark].note) }
        }
    }

    /// Whether there is any feedback to keep. Selection alone isn't feedback.
    var isEmpty: Bool {
        approved.isEmpty && excluded.isEmpty && takes.isEmpty && placedMarks.isEmpty && imageNotes.isEmpty
    }

    func isValid(imageCount: Int) -> Bool {
        let images = 0..<imageCount
        return images.contains(selection) && approved.isSubset(of: images) && excluded.isSubset(of: images)
            && excluded.isDisjoint(with: approved) && imageNotes.keys.allSatisfy(images.contains)
            && placedMarks.allSatisfy { images.contains($0.entry.image) }
            && Set(takes.map(\.id)).count == takes.count
            && takes.allSatisfy { take in
                take.visits.first?.time == 0 && take.visits.allSatisfy { images.contains($0.image) }
                    && take.marks.allSatisfy { images.contains($0.image) }
            }
    }
}

nonisolated struct BatchSnapshot: Sendable {
    let store: BatchStore
    let images: [BatchImage]
    var progress: BatchProgress
    var transcripts: [UUID: TranscriptionOutput]
}
