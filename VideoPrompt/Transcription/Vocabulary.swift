import Foundation

/// A word the speech engine tends to mishear, and what it mishears it as.
nonisolated struct VocabularyTerm: Sendable, Equatable, Codable, Identifiable {
    var id = UUID()
    /// How the word should appear in the transcript, such as `Jev`.
    var word: String
    /// Comma-separated words or phrases the engine writes instead, such as `Jeff, Jeb`.
    var heardAs: String

    init(id: UUID = UUID(), word: String = "", heardAs: String = "") {
        self.id = id
        self.word = word
        self.heardAs = heardAs
    }

    /// The trimmed, non-empty misheard forms, longest first so longer phrases win.
    var misheardForms: [String] {
        heardAs.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .sorted { $0.count > $1.count }
    }
}

/// Fixes transcripts with the user's vocabulary: each misheard form becomes the intended word.
///
/// Matching ignores case and only replaces whole words, so `Jeff` → `Jev` also turns `Jeff's`
/// into `Jev's` but leaves `Jefferson` alone.
nonisolated struct Vocabulary: Sendable, Equatable {
    var terms: [VocabularyTerm]

    init(terms: [VocabularyTerm] = []) {
        self.terms = terms
    }

    /// Terms with a word and at least one misheard form.
    var activeTerms: [VocabularyTerm] {
        terms.filter { !$0.word.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !$0.misheardForms.isEmpty }
    }

    /// Words to tell an engine that accepts a word list, such as ElevenLabs' keyterms: every
    /// row's word, including rows without misheard forms, once each, in order.
    var keyterms: [String] {
        var seen: Set<String> = []
        return terms.compactMap { term in
            let word = term.word.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !word.isEmpty, seen.insert(word.lowercased()).inserted else { return nil }
            return word
        }
    }

    /// Replaces misheard forms in one pass, so a replacement is never matched again.
    /// Where forms overlap, the longest wins.
    func correct(_ text: String) -> String {
        var result = ""
        var cursor = text.startIndex
        for (range, word) in replacements(in: text) {
            result += text[cursor..<range.lowerBound]
            result += word
            cursor = range.upperBound
        }
        result += text[cursor...]
        return result
    }

    /// Corrects a sentence's timed tokens the same way as `correct(_:)`, keeping word timing.
    ///
    /// A replacement inside one token edits that token. A misheard phrase spanning several tokens,
    /// such as `quill oh`, becomes one token from the first one's start to the last one's end,
    /// with the lowest of their confidences.
    func correct(_ tokens: [TimedToken]) -> [TimedToken] {
        let text = tokens.map(\.text).joined()
        let matches = replacements(in: text)
        guard !matches.isEmpty else { return tokens }

        var tokenRanges: [Range<String.Index>] = []
        var cursor = text.startIndex
        for token in tokens {
            let end = text.utf8.index(cursor, offsetBy: token.text.utf8.count)
            tokenRanges.append(cursor..<end)
            cursor = end
        }

        var result: [TimedToken] = []
        var index = 0
        var pending = matches[...]
        while index < tokens.count {
            let range = tokenRanges[index]
            guard let match = pending.first, match.range.lowerBound < range.upperBound else {
                result.append(tokens[index])
                index += 1
                continue
            }
            // Merge every token the match touches, then rewrite their combined text.
            var last = index
            var reach = match.range.upperBound
            for next in pending where next.range.lowerBound < tokenRanges[last].upperBound {
                reach = max(reach, next.range.upperBound)
                while last + 1 < tokens.count, tokenRanges[last + 1].lowerBound < reach { last += 1 }
            }
            let merged = tokenRanges[index].lowerBound..<tokenRanges[last].upperBound
            var rewritten = ""
            var position = merged.lowerBound
            while let next = pending.first, next.range.lowerBound < merged.upperBound {
                rewritten += text[position..<next.range.lowerBound]
                rewritten += next.word
                position = next.range.upperBound
                pending = pending.dropFirst()
            }
            rewritten += text[position..<merged.upperBound]
            let group = tokens[index...last]
            let confidences = group.compactMap(\.confidence)
            result.append(TimedToken(
                text: rewritten,
                start: group.map(\.start).min() ?? tokens[index].start,
                end: group.map(\.end).max() ?? tokens[last].end,
                confidence: confidences.min()
            ))
            index = last + 1
        }
        return result
    }

    /// Every misheard form in `text`, in order, with the word that replaces it.
    private func replacements(in text: String) -> [(range: Range<String.Index>, word: String)] {
        var wordForForm: [String: String] = [:]
        for term in activeTerms {
            let word = term.word.trimmingCharacters(in: .whitespacesAndNewlines)
            for form in term.misheardForms where wordForForm[form.lowercased()] == nil {
                wordForForm[form.lowercased()] = word
            }
        }
        guard !wordForForm.isEmpty else { return [] }

        let alternatives = wordForForm.keys
            .sorted { ($0.count, $0) > ($1.count, $1) }
            .map { NSRegularExpression.escapedPattern(for: $0) }
            .joined(separator: "|")
        let pattern = "(?<![\\p{L}\\p{N}])(?:" + alternatives + ")(?![\\p{L}\\p{N}])"
        guard let expression = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }

        return expression.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            guard let range = Range(match.range, in: text), let word = wordForForm[text[range].lowercased()] else { return nil }
            return (range, word)
        }
    }
}

/// Reads and writes the vocabulary in `UserDefaults`.
nonisolated struct VocabularyStorage: Sendable {
    static let defaultsKey = "vocabulary"

    /// `nil` uses `UserDefaults.standard`; tests pass a throwaway suite.
    var suiteName: String?

    private var defaults: UserDefaults {
        suiteName.flatMap(UserDefaults.init(suiteName:)) ?? .standard
    }

    func load() -> [VocabularyTerm] {
        guard let data = defaults.data(forKey: Self.defaultsKey),
              let terms = try? JSONDecoder().decode([VocabularyTerm].self, from: data)
        else { return [] }
        return terms
    }

    func save(_ terms: [VocabularyTerm]) {
        guard let data = try? JSONEncoder().encode(terms) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
    }
}
