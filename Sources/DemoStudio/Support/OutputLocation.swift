import Foundation

/// Resolves where finished recordings are stored on disk.
enum OutputLocation {
    static let folderName = "DemoStudio"
    static let fileExtension = "mp4"

    private static let timestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        return formatter
    }()

    static var directory: URL {
        let movies = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Movies")
        return movies.appendingPathComponent(folderName, isDirectory: true)
    }

    /// Creates the recordings folder if needed and returns a collision-free file URL.
    static func makeRecordingURL(date: Date = Date()) throws -> URL {
        let directory = directory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let base = "Recording-\(timestampFormatter.string(from: date))"
        var candidate = directory.appendingPathComponent(base).appendingPathExtension(fileExtension)

        var suffix = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = directory
                .appendingPathComponent("\(base)-\(suffix)")
                .appendingPathExtension(fileExtension)
            suffix += 1
        }
        return candidate
    }
}
