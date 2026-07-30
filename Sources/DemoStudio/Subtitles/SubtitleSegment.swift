import Foundation

/// One timed caption cue, ready to write to SRT or burn into a video frame.
struct SubtitleSegment: Equatable, Sendable {
    var start: TimeInterval
    var end: TimeInterval
    var text: String

    var duration: TimeInterval { max(0, end - start) }

    var isValid: Bool {
        end > start && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

enum SubtitleFormatting {
    /// Groups word-level speech segments into readable cues.
    static func makeCues(
        from words: [SubtitleSegment],
        maxDuration: TimeInterval = 3.5,
        maxCharacters: Int = 28
    ) -> [SubtitleSegment] {
        var cues: [SubtitleSegment] = []
        var currentText = ""
        var cueStart: TimeInterval?
        var cueEnd: TimeInterval = 0

        func flush() {
            guard let start = cueStart else { return }
            let trimmed = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, cueEnd > start {
                cues.append(SubtitleSegment(start: start, end: cueEnd, text: trimmed))
            }
            currentText = ""
            cueStart = nil
        }

        for word in words where word.isValid {
            let piece = word.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !piece.isEmpty else { continue }

            if cueStart == nil {
                cueStart = word.start
                currentText = piece
                cueEnd = word.end
                continue
            }

            let tentative = currentText + piece
            let wouldBeLong = tentative.count > maxCharacters
            let wouldBeSlow = word.end - (cueStart ?? word.start) > maxDuration
            let punctuates = piece.contains(where: { "。！？；，、.!?;,".contains($0) })

            if wouldBeLong || wouldBeSlow {
                flush()
                cueStart = word.start
                currentText = piece
                cueEnd = word.end
            } else {
                currentText = tentative
                cueEnd = word.end
                if punctuates && tentative.count >= 8 {
                    flush()
                }
            }
        }
        flush()
        return cues
    }
}
