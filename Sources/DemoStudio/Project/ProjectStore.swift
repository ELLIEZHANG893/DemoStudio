import AVFoundation
import AppKit
import Foundation

/// A `.demostudio` package is a folder holding the untouched media plus a manifest of edits:
///
/// ```
/// Recording 2026-12-16 14.30.demostudio/
/// ├── project.json      manifest + every edit
/// ├── screen.mp4        screen and recorded audio, no cursor, no effects
/// ├── camera.mov        optional camera (and narration voice)
/// ├── cursor.json       pointer positions, clicks and shapes
/// ├── cursors/*.png     pointer shapes seen while recording
/// ├── assets/           user images copied in, e.g. a custom background
/// └── thumbnail.jpg
/// ```
///
/// All paths in the manifest are relative, so the package can be moved or copied as a whole.
enum ProjectStore {
    static let fileExtension = "demostudio"
    static let manifestName = "project.json"
    static let thumbnailName = "thumbnail.jpg"

    static var libraryURL: URL { OutputLocation.directory }

    static var exportsURL: URL {
        libraryURL.appendingPathComponent("Exports", isDirectory: true)
    }

    private static let nameFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return formatter
    }()

    /// Creates an empty package for a new take.
    static func makePackage(date: Date = Date()) throws -> URL {
        try FileManager.default.createDirectory(at: libraryURL, withIntermediateDirectories: true)
        let base = "录屏 \(nameFormatter.string(from: date))"
        var candidate = libraryURL.appendingPathComponent(base).appendingPathExtension(fileExtension)
        var suffix = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = libraryURL
                .appendingPathComponent("\(base) \(suffix)")
                .appendingPathExtension(fileExtension)
            suffix += 1
        }
        try FileManager.default.createDirectory(at: candidate, withIntermediateDirectories: true)
        return candidate
    }

    static func displayName(of package: URL) -> String {
        package.deletingPathExtension().lastPathComponent
    }

    // MARK: - Manifest

    static func load(_ package: URL) throws -> ProjectManifest {
        let url = package.appendingPathComponent(manifestName)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw ProjectError.missingManifest
        }
        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let manifest: ProjectManifest
        do {
            manifest = try decoder.decode(ProjectManifest.self, from: data)
        } catch {
            throw ProjectError.unreadable(error)
        }
        guard manifest.format <= ProjectManifest.currentFormat else {
            throw ProjectError.tooNew
        }
        let screenURL = package.appendingPathComponent(manifest.screen.file)
        guard FileManager.default.fileExists(atPath: screenURL.path) else {
            throw ProjectError.missingMedia(manifest.screen.file)
        }
        return manifest
    }

    /// Writes to a temporary file first and swaps it in, so a failed save can never leave a
    /// half-written manifest in place of the last good one.
    static func save(_ manifest: ProjectManifest, to package: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(manifest)
        try data.write(to: package.appendingPathComponent(manifestName), options: .atomic)
    }

    /// Copies a user-picked file into the package and returns its relative path.
    static func importAsset(_ source: URL, into package: URL) throws -> String {
        let assets = package.appendingPathComponent("assets", isDirectory: true)
        try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
        let name = "\(UUID().uuidString.prefix(8))-\(source.lastPathComponent)"
        let destination = assets.appendingPathComponent(name)
        let didAccess = source.startAccessingSecurityScopedResource()
        defer { if didAccess { source.stopAccessingSecurityScopedResource() } }
        try FileManager.default.copyItem(at: source, to: destination)
        return "assets/\(name)"
    }

    // MARK: - Library

    struct Summary: Identifiable, Equatable {
        var url: URL
        var name: String
        var createdAt: Date
        var duration: Double
        var hasCamera: Bool

        var id: URL { url }
    }

    static func listProjects() -> [Summary] {
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: libraryURL,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        return urls
            .filter { $0.pathExtension == fileExtension }
            .compactMap { url -> Summary? in
                guard let manifest = try? load(url) else { return nil }
                return Summary(
                    url: url,
                    name: displayName(of: url),
                    createdAt: manifest.createdAt,
                    duration: manifest.duration,
                    hasCamera: manifest.camera != nil
                )
            }
            .sorted { $0.createdAt > $1.createdAt }
    }

    static func thumbnailURL(for package: URL) -> URL {
        package.appendingPathComponent(thumbnailName)
    }

    /// Grabs a frame a little way in, where the first click has usually happened.
    static func writeThumbnail(for package: URL, screenFile: String) async {
        let asset = AVURLAsset(url: package.appendingPathComponent(screenFile))
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 640, height: 640)
        let duration = (try? await asset.load(.duration).seconds) ?? 0
        let time = CMTime(seconds: min(1.0, max(0, duration / 2)), preferredTimescale: 600)
        guard let image = try? await generator.image(at: time).image else { return }
        let rep = NSBitmapImageRep(cgImage: image)
        guard let data = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.8]) else {
            return
        }
        try? data.write(to: thumbnailURL(for: package))
    }
}

enum ProjectError: LocalizedError {
    case missingManifest
    case unreadable(Error)
    case tooNew
    case missingMedia(String)

    var errorDescription: String? {
        switch self {
        case .missingManifest: return "这不是一个完整的 Demo Studio 工程。"
        case .unreadable: return "工程文件已损坏，无法读取。"
        case .tooNew: return "这个工程由更新版本的 Demo Studio 创建，请先升级应用。"
        case .missingMedia(let file): return "工程缺少素材文件「\(file)」，可能被移动或删除。"
        }
    }
}
