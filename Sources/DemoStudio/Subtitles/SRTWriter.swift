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

    private static func format(_ time: TimeInterval) -> String {
        let totalMilliseconds = max(0, Int((time * 1000).rounded()))
        let hours = totalMilliseconds / 3_600_000
        let minutes = (totalMilliseconds % 3_600_000) / 60_000
        let seconds = (totalMilliseconds % 60_000) / 1000
        let milliseconds = totalMilliseconds % 1000
        return String(format: "%02d:%02d:%02d,%03d", hours, minutes, seconds, milliseconds)
    }
}
