import CryptoKit
import Foundation

/// Downloads and keeps the files the Whisper caption engine needs: the speech model and the
/// small Silero voice-activity model. They are fetched on first use (≈ 575 MB) into the app's
/// Application Support folder rather than shipped in the app, which stays a few MB.
@MainActor
final class WhisperModelStore: NSObject, ObservableObject {
    static let shared = WhisperModelStore()

    struct ModelFile: Sendable {
        let name: String
        let size: Int64
        let sha256: String
        /// Tried in order; the second is a mirror for networks where Hugging Face is slow.
        let urls: [URL]
    }

    nonisolated static let speechModel = ModelFile(
        name: "ggml-large-v3-turbo-q5_0.bin",
        size: 574_041_195,
        sha256: "394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2",
        urls: [
            URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo-q5_0.bin")!,
            URL(string: "https://hf-mirror.com/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo-q5_0.bin")!
        ]
    )

    nonisolated static let voiceActivityModel = ModelFile(
        name: "ggml-silero-v5.1.2.bin",
        size: 885_098,
        sha256: "29940d98d42b91fbd05ce489f3ecf7c72f0a42f027e4875919a28fb4c04ea2cf",
        urls: [
            URL(string: "https://huggingface.co/ggml-org/whisper-vad/resolve/main/ggml-silero-v5.1.2.bin")!,
            URL(string: "https://hf-mirror.com/ggml-org/whisper-vad/resolve/main/ggml-silero-v5.1.2.bin")!
        ]
    )

    nonisolated static var totalDownloadSize: Int64 { speechModel.size + voiceActivityModel.size }

    enum State: Equatable {
        case missing
        case downloading(fraction: Double)
        case ready
        case failed(String)
    }

    @Published private(set) var state: State = .missing

    nonisolated static var directory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("DemoStudio/Whisper", isDirectory: true)
    }

    nonisolated static func location(of file: ModelFile) -> URL {
        directory.appendingPathComponent(file.name)
    }

    /// Both files are present at their expected size (the hash is checked once, on download).
    nonisolated static var isInstalled: Bool {
        [speechModel, voiceActivityModel].allSatisfy { file in
            let attributes = try? FileManager.default.attributesOfItem(atPath: location(of: file).path)
            return (attributes?[.size] as? NSNumber)?.int64Value == file.size
        }
    }

    private var downloadTask: Task<Void, Never>?
    private var activeSession: URLSession?

    override private init() {
        super.init()
        refresh()
    }

    func refresh() {
        if case .downloading = state { return }
        state = Self.isInstalled ? .ready : .missing
    }

    func download() {
        if case .downloading = state { return }
        state = .downloading(fraction: 0)
        downloadTask = Task { [weak self] in
            guard let self else { return }
            do {
                try FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
                var completed: Int64 = 0
                for file in [Self.voiceActivityModel, Self.speechModel] {
                    let base = completed
                    try await self.fetch(file) { received in
                        let fraction = Double(base + received) / Double(Self.totalDownloadSize)
                        Task { @MainActor [weak self] in
                            guard let self, case .downloading = self.state else { return }
                            self.state = .downloading(fraction: min(0.999, fraction))
                        }
                    }
                    completed += file.size
                }
                self.state = .ready
            } catch is CancellationError {
                self.state = Self.isInstalled ? .ready : .missing
            } catch {
                self.state = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }
            self.downloadTask = nil
        }
    }

    func cancelDownload() {
        downloadTask?.cancel()
        activeSession?.invalidateAndCancel()
    }

    func remove() {
        cancelDownload()
        try? FileManager.default.removeItem(at: Self.directory)
        state = .missing
    }

    // MARK: - Download

    private func fetch(_ file: ModelFile, progress: @escaping @Sendable (Int64) -> Void) async throws {
        let destination = Self.location(of: file)
        if let attributes = try? FileManager.default.attributesOfItem(atPath: destination.path),
           (attributes[.size] as? NSNumber)?.int64Value == file.size {
            progress(file.size)
            return
        }

        var lastError: Error = WhisperModelError.downloadFailed(nil)
        for url in file.urls {
            try Task.checkCancellation()
            do {
                let temporary = try await downloadFile(from: url, progress: progress)
                defer { try? FileManager.default.removeItem(at: temporary) }
                try await Self.verify(temporary, against: file)
                try? FileManager.default.removeItem(at: destination)
                try FileManager.default.moveItem(at: temporary, to: destination)
                return
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as URLError where error.code == .cancelled {
                if Task.isCancelled { throw CancellationError() }
                lastError = error
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    /// Downloads to a temporary file we own, reporting bytes received.
    private func downloadFile(from url: URL, progress: @escaping @Sendable (Int64) -> Void) async throws -> URL {
        let delegate = DownloadDelegate(progress: progress)
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 6 * 60 * 60
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        activeSession = session
        defer {
            session.finishTasksAndInvalidate()
            activeSession = nil
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                delegate.continuation = continuation
                session.downloadTask(with: url).resume()
            }
        } onCancel: {
            session.invalidateAndCancel()
        }
    }

    nonisolated private static func verify(_ url: URL, against file: ModelFile) async throws {
        try await Task.detached(priority: .utility) {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            var hasher = SHA256()
            var size: Int64 = 0
            while let chunk = try handle.read(upToCount: 8 << 20), !chunk.isEmpty {
                hasher.update(data: chunk)
                size += Int64(chunk.count)
            }
            let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
            guard size == file.size, digest == file.sha256 else {
                throw WhisperModelError.corrupted
            }
        }.value
    }
}

enum WhisperModelError: LocalizedError {
    case downloadFailed(Int?)
    case corrupted

    var errorDescription: String? {
        switch self {
        case .downloadFailed(let status?):
            return "识别模型下载失败（HTTP \(status)），请检查网络后重试"
        case .downloadFailed(nil):
            return "识别模型下载失败，请检查网络后重试"
        case .corrupted:
            return "下载的识别模型不完整，请重试"
        }
    }
}

private final class DownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    var continuation: CheckedContinuation<URL, Error>?
    private let progress: @Sendable (Int64) -> Void
    private let lock = NSLock()

    init(progress: @escaping @Sendable (Int64) -> Void) {
        self.progress = progress
    }

    private func finish(_ result: Result<URL, Error>) {
        lock.lock()
        let continuation = self.continuation
        self.continuation = nil
        lock.unlock()
        continuation?.resume(with: result)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        progress(totalBytesWritten)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        if let response = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(response.statusCode) {
            finish(.failure(WhisperModelError.downloadFailed(response.statusCode)))
            return
        }
        // The system deletes `location` when this method returns, so move it somewhere ours.
        let kept = FileManager.default.temporaryDirectory
            .appendingPathComponent("whisper-download-\(UUID().uuidString)")
        do {
            try FileManager.default.moveItem(at: location, to: kept)
            finish(.success(kept))
        } catch {
            finish(.failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            finish(.failure(error))
        }
    }

    func urlSession(_ session: URLSession, didBecomeInvalidWithError error: Error?) {
        finish(.failure(error ?? URLError(.cancelled)))
    }
}
