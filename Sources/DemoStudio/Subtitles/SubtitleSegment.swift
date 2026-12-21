import Foundation

/// One timed caption cue, ready to write to SRT or burn into a video frame.
struct SubtitleSegment: Equatable, Sendable, Codable {
    var start: TimeInterval
    var end: TimeInterval
    var text: String

    var duration: TimeInterval { max(0, end - start) }

    var isValid: Bool {
        end > start + 0.01 && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

enum SubtitleFormatting {
    /// Groups word-level speech segments into readable cues.
    static func makeCues(
        from words: [SubtitleSegment],
        maxDuration: TimeInterval = 2.8,
        maxCharacters: Int = 20
    ) -> [SubtitleSegment] {
        var cues: [SubtitleSegment] = []
        var currentText = ""
        var cueStart: TimeInterval?
        var cueEnd: TimeInterval = 0

        func flush() {
            guard let start = cueStart else { return }
            let trimmed = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
            // Speech sometimes returns zero-length durations; keep a readable floor.
            let end = max(cueEnd, start + 0.6)
            if !trimmed.isEmpty {
                cues.append(SubtitleSegment(start: start, end: end, text: trimmed))
            }
            currentText = ""
            cueStart = nil
        }

        for word in words {
            let piece = word.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !piece.isEmpty else { continue }
            let wordEnd = max(word.end, word.start + 0.08)

            if cueStart == nil {
                cueStart = word.start
                currentText = piece
                cueEnd = wordEnd
                continue
            }

            let tentative = joined(currentText, piece)
            let wouldBeLong = tentative.count > maxCharacters
            let wouldBeSlow = wordEnd - (cueStart ?? word.start) > maxDuration
            let punctuates = piece.contains(where: { "。！？；，、.!?;,".contains($0) })

            if wouldBeLong || wouldBeSlow {
                flush()
                cueStart = word.start
                currentText = piece
                cueEnd = wordEnd
            } else {
                currentText = tentative
                cueEnd = wordEnd
                if punctuates && tentative.count >= 8 {
                    flush()
                }
            }
        }
        flush()
        return cues
    }

    /// Glues recognized pieces back into text: no space between Chinese characters, but one
    /// between Latin words ("Demo" + "Studio" → "Demo Studio", "用" + "Demo" → "用Demo").
    static func joined(_ text: String, _ piece: String) -> String {
        guard let last = text.last, let first = piece.first,
              isLatinWordCharacter(last), isLatinWordCharacter(first) else { return text + piece }
        return text + " " + piece
    }

    private static func isLatinWordCharacter(_ character: Character) -> Bool {
        character.isASCII && (character.isLetter || character.isNumber)
    }

    /// When Speech returns a full transcript without usable per-word timestamps (common for
    /// Chinese URL recognition), spread the text across the audio duration so SRT / burn-in
    /// still have something to show.
    static func estimateCues(
        from transcript: String,
        in duration: TimeInterval,
        offset: TimeInterval = 0,
        maxCharacters: Int = 18
    ) -> [SubtitleSegment] {
        let cleaned = transcript
            .replacingOccurrences(of: "\n", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, duration > 0.2 else { return [] }

        var pieces: [String] = []
        var current = ""
        for character in cleaned {
            current.append(character)
            let isPunctuation = "。！？；，、.!?;,".contains(character)
            if current.count >= maxCharacters || (isPunctuation && current.count >= 6) {
                pieces.append(current.trimmingCharacters(in: .whitespacesAndNewlines))
                current = ""
            }
        }
        if !current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            pieces.append(current.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        guard !pieces.isEmpty else { return [] }

        let weights = pieces.map { Double(max(1, $0.count)) }
        let totalWeight = weights.reduce(0, +)
        var cursor = offset
        var cues: [SubtitleSegment] = []
        for (index, piece) in pieces.enumerated() {
            let share = duration * (weights[index] / totalWeight)
            let end = index == pieces.count - 1
                ? offset + duration
                : min(offset + duration, cursor + max(0.8, share))
            cues.append(SubtitleSegment(start: cursor, end: max(end, cursor + 0.6), text: piece))
            cursor = end
        }
        return cues
    }
}
