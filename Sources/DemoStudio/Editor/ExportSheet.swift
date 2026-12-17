import AppKit
import SwiftUI

struct ExportSheet: View {
    @ObservedObject var model: EditorModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("导出视频").font(.system(size: 17, weight: .semibold))
                Spacer()
                Text("MP4 · 16:9 · H.264").font(.system(size: 11)).foregroundStyle(.secondary)
            }

            switch model.exportState {
            case .idle, .failed:
                options
            case .running(let progress):
                running(progress)
            case .finished(let url):
                finished(url)
            }
        }
        .padding(22)
        .frame(width: 440)
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text("分辨率").font(.system(size: 12, weight: .medium))
                Picker("", selection: $model.exportOptions.resolution) {
                    ForEach(ExportResolution.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("画质").font(.system(size: 12, weight: .medium))
                Picker("", selection: $model.exportOptions.quality) {
                    ForEach(ExportQuality.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                Text(model.exportOptions.quality.hint)
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("帧率").font(.system(size: 12, weight: .medium))
                Picker("", selection: $model.exportOptions.frameRate) {
                    Text("30 fps").tag(30)
                    Text("60 fps").tag(60)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                if model.manifest.screen.frameRate < model.exportOptions.frameRate {
                    Text("画面录制于 \(model.manifest.screen.frameRate) fps；光标与镜头动画按 \(model.exportOptions.frameRate) fps 渲染，更顺滑。")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            Toggle("同时导出 SRT 字幕文件", isOn: $model.exportOptions.writesSRT)
                .disabled(model.edit.captions.isEmpty)

            VStack(alignment: .leading, spacing: 4) {
                summaryRow("时长", formatTime(model.trimEnd - model.trimStart, precise: true))
                summaryRow("大小", "最多约 \(Self.byteString(model.exportOptions.estimatedBytes(duration: model.trimEnd - model.trimStart)))")
                summaryRow("缩放", "\(model.edit.zoomSegments.count) 段")
                summaryRow("字幕", model.edit.captionStyle.isVisible && !model.edit.captions.isEmpty ? "烧录进画面" : "不显示")
            }
            .padding(12)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))

            if case .failed(let message) = model.exportState {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Button("取消") {
                    model.exportState = .idle
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Spacer()
                Button("另存为…") { saveAs() }
                Button("导出到「影片/DemoStudio/Exports」") {
                    model.export(to: uniqueURL(model.defaultExportURL))
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
            }
        }
    }

    private func running(_ progress: Double) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ProgressView(value: progress)
            HStack {
                Text("正在导出… \(Int(progress * 100))%")
                    .font(.system(size: 12))
                    .monospacedDigit()
                Spacer()
                Button("停止导出") { model.cancelExport() }
            }
            Text("可以继续浏览，导出期间请不要关闭这个窗口。")
                .font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }

    private func finished(_ url: URL) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("导出完成", systemImage: "checkmark.circle.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.green)
            Text(fileSummary(url))
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            HStack {
                Button("完成") {
                    model.exportState = .idle
                    dismiss()
                }
                Spacer()
                Button("在 Finder 中显示") {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
                Button("播放") { NSWorkspace.shared.open(url) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func fileSummary(_ url: URL) -> String {
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap { $0 } ?? 0
        return bytes > 0 ? "\(url.lastPathComponent) · \(Self.byteString(Int64(bytes)))" : url.lastPathComponent
    }

    private static func byteString(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(bytes, 0), countStyle: .file)
    }

    private func summaryRow(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).font(.system(size: 11.5)).foregroundStyle(.secondary).frame(width: 40, alignment: .leading)
            Text(value).font(.system(size: 11.5))
            Spacer()
        }
    }

    private func saveAs() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.mpeg4Movie]
        panel.nameFieldStringValue = model.defaultExportURL.lastPathComponent
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        model.export(to: url)
    }

    private func uniqueURL(_ url: URL) -> URL {
        var candidate = url
        var index = 2
        let base = url.deletingPathExtension().lastPathComponent
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = url.deletingLastPathComponent()
                .appendingPathComponent("\(base) \(index)")
                .appendingPathExtension("mp4")
            index += 1
        }
        return candidate
    }
}
