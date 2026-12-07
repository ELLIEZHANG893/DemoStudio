import AVFoundation
import AVKit
import AppKit
import Combine
import Foundation

@MainActor
final class VideoEditorViewModel: ObservableObject {
    let sourceURL: URL
    let player: AVPlayer

    @Published var segments: [SubtitleSegment] = []
    @Published var subtitleLanguage: SubtitleLanguage = .automatic
    @Published var trimStart: Double = 0
    @Published var trimEnd: Double = 1
    @Published var duration: Double = 1
    @Published private(set) var currentTime: Double = 0
    @Published var burnsSubtitles = true
    @Published private(set) var isTranscribing = false
    @Published private(set) var isExporting = false
    @Published private(set) var isRecordingNarration = false
    @Published private(set) var isSavingNarration = false
    @Published private(set) var status: String?
    @Published var errorMessage: String?

    private let shouldAutoTranscribe: Bool
    private var timeObserver: Any?
    private var narrationRecorder: CameraNarrationRecorder?
    private var narrationURL: URL?

    init(sourceURL: URL, autoTranscribe: Bool) {
        self.sourceURL = sourceURL
        shouldAutoTranscribe = autoTranscribe
        player = AVPlayer(url: sourceURL)
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 8),
            queue: .main
        ) { [weak self] time in
            Task { @MainActor in self?.currentTime = time.seconds }
        }
        Task { await loadDuration() }
    }

    func stopObservingPlayback() {
        guard let timeObserver else { return }
        player.removeTimeObserver(timeObserver)
        self.timeObserver = nil
    }

    var previewSubtitle: SubtitleSegment? {
        segments.last { currentTime >= $0.start && currentTime < $0.end }
    }

    func prepare() {
        guard shouldAutoTranscribe, segments.isEmpty, !isTranscribing else { return }
        transcribe()
    }

    func transcribe(from audioVideoURL: URL? = nil) {
        guard !isTranscribing else { return }
        isTranscribing = true
        status = "正在识别讲解内容…"
        let transcriptionURL = audioVideoURL ?? sourceURL
        Task {
            guard await ensureSpeechPermission() else {
                isTranscribing = false
                status = "需要语音识别权限才能生成字幕"
                return
            }
            do {
                segments = try await SubtitleGenerator.transcribe(
                    for: transcriptionURL,
                    language: subtitleLanguage
                ) { [weak self] value in
                    Task { @MainActor in
                        self?.status = "正在识别讲解内容… \(Int(value * 100))%"
                    }
                }
                status = "已生成 \(segments.count) 条字幕，可逐条修改文字和时间"
            } catch {
                status = nil
                errorMessage = error.localizedDescription
            }
            isTranscribing = false
        }
    }

    func seek(to seconds: Double) {
        player.seek(to: CMTime(seconds: max(0, seconds), preferredTimescale: 600))
    }

    func exportSRT() {
        do {
            let url = try SubtitleGenerator.exportSRT(trimmedSubtitleSegments(), beside: editedOutputURL)
            status = "已保存字幕：\(url.lastPathComponent)"
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func startNarration() {
        guard !isRecordingNarration, !isSavingNarration else { return }
        Task {
            guard await ensureCameraPermission(), await ensureMicrophonePermission() else { return }
            let recorder = CameraNarrationRecorder()
            narrationRecorder = recorder
            do {
                try await recorder.start()
                isRecordingNarration = true
                narrationURL = nil
                status = "正在录制画中画讲解：播放视频并讲解，完成后按停止"
                seek(to: 0)
                player.play()
            } catch {
                narrationRecorder = nil
                errorMessage = error.localizedDescription
            }
        }
    }

    func stopNarration() {
        guard isRecordingNarration, !isSavingNarration, let recorder = narrationRecorder else { return }
        isSavingNarration = true
        player.pause()
        status = "正在保存画中画讲解…"
        Task {
            do {
                narrationURL = try await recorder.stop()
                status = "正在合成画中画预览…"
                let previewURL = FileManager.default.temporaryDirectory
                    .appendingPathComponent("DemoStudio-Narration", isDirectory: true)
                    .appendingPathComponent("Preview-\(UUID().uuidString).mp4")
                try await VideoCompositionExporter.export(
                    sourceURL: sourceURL,
                    narrationURL: narrationURL,
                    trimStart: 0,
                    trimEnd: duration,
                    to: previewURL
                )
                player.replaceCurrentItem(with: AVPlayerItem(url: previewURL))
                status = "画中画讲解已添加；预览与导出均会包含摄像头画面和声音"
                if shouldAutoTranscribe, segments.isEmpty, let narrationURL {
                    transcribe(from: narrationURL)
                }
            } catch {
                errorMessage = error.localizedDescription
                status = nil
            }
            recorder.stopSession()
            narrationRecorder = nil
            isSavingNarration = false
            isRecordingNarration = false
        }
    }

    var activeNarrationRecorder: CameraNarrationRecorder? { narrationRecorder }

    func export() {
        guard !isExporting else { return }
        guard !isRecordingNarration, !isSavingNarration else {
            errorMessage = "请先停止画中画讲解，再导出视频。"
            return
        }
        isExporting = true
        status = "正在导出 MP4…"
        Task {
            do {
                let baseName = sourceURL.deletingPathExtension().lastPathComponent
                let baseURL = sourceURL.deletingLastPathComponent()
                    .appendingPathComponent("\(baseName)-剪辑临时.mp4")
                let finalURL = editedOutputURL
                try await VideoCompositionExporter.export(
                    sourceURL: sourceURL,
                    narrationURL: narrationURL,
                    trimStart: trimStart,
                    trimEnd: trimEnd,
                    to: baseURL
                )

                if burnsSubtitles && !segments.isEmpty {
                    let trimmed = trimmedSubtitleSegments()
                    try await SubtitleBurner.burn(
                        videoURL: baseURL,
                        segments: trimmed,
                        outputURL: finalURL
                    )
                } else {
                    if FileManager.default.fileExists(atPath: finalURL.path) {
                        try FileManager.default.removeItem(at: finalURL)
                    }
                    try FileManager.default.moveItem(at: baseURL, to: finalURL)
                }
                if !segments.isEmpty {
                    _ = try SubtitleGenerator.exportSRT(trimmedSubtitleSegments(), beside: finalURL)
                }
                status = "已导出：\(finalURL.lastPathComponent)"
                NSWorkspace.shared.activateFileViewerSelecting([finalURL])
            } catch {
                status = nil
                errorMessage = error.localizedDescription
            }
            isExporting = false
        }
    }

    private func loadDuration() async {
        do {
            let asset = AVURLAsset(url: sourceURL)
            let loadedDuration = CMTimeGetSeconds(try await asset.load(.duration))
            guard loadedDuration.isFinite, loadedDuration > 0 else { return }
            duration = loadedDuration
            trimEnd = loadedDuration
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func ensureSpeechPermission() async -> Bool {
        switch SpeechPermission.status {
        case .granted: return true
        case .undetermined: return await SpeechPermission.request()
        case .denied:
            errorMessage = "请在系统设置中允许 Demo Studio 使用语音识别。"
            return false
        }
    }

    private func ensureCameraPermission() async -> Bool {
        switch CameraPermission.status {
        case .granted: return true
        case .undetermined: return await CameraPermission.request()
        case .denied:
            errorMessage = "请在系统设置中允许 Demo Studio 使用摄像头。"
            return false
        }
    }

    private func ensureMicrophonePermission() async -> Bool {
        switch MicrophonePermission.status {
        case .granted: return true
        case .undetermined: return await MicrophonePermission.request()
        case .denied:
            errorMessage = "请在系统设置中允许 Demo Studio 使用麦克风。"
            return false
        }
    }

    private func trimmedSubtitleSegments() -> [SubtitleSegment] {
        segments.compactMap { segment -> SubtitleSegment? in
            let start = max(segment.start, trimStart)
            let end = min(segment.end, trimEnd)
            guard end > start else { return nil }
            return SubtitleSegment(start: start - trimStart, end: end - trimStart, text: segment.text)
        }
    }

    private var editedOutputURL: URL {
        sourceURL.deletingLastPathComponent()
            .appendingPathComponent(sourceURL.deletingPathExtension().lastPathComponent + "-DemoStudio")
            .appendingPathExtension("mp4")
    }
}
