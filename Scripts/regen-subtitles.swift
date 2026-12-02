import Foundation

/// CLI harness: regenerate subtitles for an existing recording.
/// Built by Scripts/regen-subtitles.sh (not part of the app target).
@main
struct RegenSubtitles {
    static func main() async {
        let args = CommandLine.arguments
        guard args.count >= 2 else {
            fputs("用法: regen-subtitles <video.mp4>\n", stderr)
            exit(2)
        }

        let videoURL = URL(fileURLWithPath: args[1]).standardizedFileURL
        guard FileManager.default.fileExists(atPath: videoURL.path) else {
            fputs("找不到文件: \(videoURL.path)\n", stderr)
            exit(1)
        }

        print("识别中: \(videoURL.lastPathComponent)")
        do {
            let result = try await SubtitleGenerator.generate(for: videoURL) { value in
                let percent = Int((value * 100).rounded())
                fputs("\r进度 \(percent)%", stderr)
                fflush(stderr)
            }
            fputs("\n", stderr)
            print("SRT: \(result.srtURL.path)")
            print("条数: \(result.segmentCount)")
            if let captioned = result.captionedVideoURL {
                print("带字幕视频: \(captioned.path)")
            } else if let burnError = result.burnErrorDescription {
                print("烧录失败: \(burnError)")
            }
            if let text = try? String(contentsOf: result.srtURL, encoding: .utf8) {
                print("--- SRT ---")
                print(text)
            }
        } catch {
            fputs("失败: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }
}
