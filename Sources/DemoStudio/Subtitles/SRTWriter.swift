import Foundation

enum SRTWriter {
    static func write(_ segments: [SubtitleSegment], to url: URL) throws {
        var lines: [String] = []
        for (index, segment) in segments.enumerated() where segment.isValid {
            lines.append("\(index + 1)")
            lines.append("\(format(segment.start)) --> \(format(segment.end))")
            lines.append(segment.text)
            lines.append("")
        }
        let data = lines.joined(separator: "\n").data(using: .utf8) ?? Data()
        try data.write(to: url, options: .atomic)
    }

    static func read(from url: URL) throws -> [SubtitleSegment] {
        let text = try String(contentsOf: url, encoding: .utf8)
        var segments: [SubtitleSegment] = []
        let blocks = text.components(separatedBy: "\n\n")
        for block in blocks {
            let lines = block
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            guard lines.count >= 3 else { continue }
            let timingLine = lines[1]
            let parts = timingLine.components(separatedBy: " --> ")
            guard parts.count == 2,
                  let start = parse(parts[0]),
                  let end = parse(parts[1])
            else { continue }
            let cueText = lines.dropFirst(2).joined(separator: " ")
            let segment = SubtitleSegment(start: start, end: end, text: cueText)
            if segment.isValid {
                segments.append(segment)
            }
        }
        return segments
    }

    private static func format(_ time: TimeInterval) -> String {
        let totalMilliseconds = max(0, Int((time * 1000).rounded()))
        let hours = totalMilliseconds / 3_600_000
        let minutes = (totalMilliseconds % 3_600_000) / 60_000
        let seconds = (totalMilliseconds % 60_000) / 1000
        let milliseconds = totalMilliseconds % 1000
        return String(format: "%02d:%02d:%02d,%03d", hours, minutes, seconds, milliseconds)
    }

    private static func parse(_ value: String) -> TimeInterval? {
        let cleaned = value.replacingOccurrences(of: ",", with: ".")
        let parts = cleaned.split(separator: ":")
        guard parts.count == 3,
              let hours = Double(parts[0]),
              let minutes = Double(parts[1]),
              let seconds = Double(parts[2])
        else { return nil }
        return hours * 3600 + minutes * 60 + seconds
    }
}
