import Foundation

enum RecordingError: LocalizedError {
    case permissionDenied
    case noDisplayAvailable
    case noWindowAvailable
    case writerSetupFailed(underlying: Error?)
    case writerFinishFailed(underlying: Error?)
    case noFramesCaptured
    case alreadyRecording
    case notRecording
    case cameraPermissionDenied
    case cameraUnavailable
    case cameraSetupFailed(underlying: Error?)
    case regionTooSmall
    case microphonePermissionDenied
    case microphoneUnavailable
    case microphoneSetupFailed(underlying: Error?)
    case speechPermissionDenied
    case speechRecognizerUnavailable
    case speechRecognitionFailed(underlying: Error?)
    case subtitleAudioExtractFailed(underlying: Error?)
    case subtitleBurnFailed(underlying: Error?)
    case subtitleEmpty
    case saveTimedOut

    var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "没有屏幕录制权限"
        case .noDisplayAvailable:
            return "找不到可录制的显示器"
        case .noWindowAvailable:
            return "找不到可录制的应用窗口"
        case .writerSetupFailed:
            return "无法创建视频文件"
        case .writerFinishFailed:
            return "视频文件写入失败"
        case .noFramesCaptured:
            return "没有捕获到任何画面"
        case .alreadyRecording:
            return "已经在录制中"
        case .notRecording:
            return "当前没有正在进行的录制"
        case .cameraPermissionDenied:
            return "没有摄像头权限"
        case .cameraUnavailable:
            return "找不到可用的摄像头"
        case .cameraSetupFailed:
            return "无法启动摄像头"
        case .regionTooSmall:
            return "选择的区域太小"
        case .microphonePermissionDenied:
            return "没有麦克风权限"
        case .microphoneUnavailable:
            return "找不到可用的麦克风"
        case .microphoneSetupFailed:
            return "无法启动麦克风"
        case .speechPermissionDenied:
            return "没有语音识别权限"
        case .speechRecognizerUnavailable:
            return "当前系统不支持语音识别"
        case .speechRecognitionFailed:
            return "字幕识别失败"
        case .subtitleAudioExtractFailed:
            return "无法从视频中提取音频"
        case .subtitleBurnFailed:
            return "字幕烧录失败"
        case .subtitleEmpty:
            return "没有识别到可生成字幕的语音"
        case .saveTimedOut:
            return "保存录制超时"
        }
    }

    var failureReason: String? {
        switch self {
        case .writerSetupFailed(let underlying),
             .writerFinishFailed(let underlying),
             .cameraSetupFailed(let underlying),
             .microphoneSetupFailed(let underlying),
             .speechRecognitionFailed(let underlying),
             .subtitleAudioExtractFailed(let underlying),
             .subtitleBurnFailed(let underlying):
            return underlying?.localizedDescription
        default:
            return nil
        }
    }

    var recoverySuggestion: String? {
        switch self {
        case .permissionDenied:
            return "请在「系统设置 → 隐私与安全性 → 屏幕录制」中勾选 Demo Studio，然后重新启动应用。系统音频也依赖这项权限。"
        case .noFramesCaptured:
            return "录制时间可能过短，请重试并录制至少 1 秒。"
        case .cameraPermissionDenied:
            return "请在「系统设置 → 隐私与安全性 → 摄像头」中勾选 Demo Studio。"
        case .cameraUnavailable:
            return "请确认摄像头没有被其他应用占用。"
        case .regionTooSmall:
            return "请重新拖动，选择至少 16 × 16 点的区域。"
        case .microphonePermissionDenied:
            return "请在「系统设置 → 隐私与安全性 → 麦克风」中勾选 Demo Studio。"
        case .microphoneUnavailable:
            return "请确认麦克风已连接，且没有被其他应用独占。"
        case .speechPermissionDenied:
            return "请在「系统设置 → 隐私与安全性 → 语音识别」中勾选 Demo Studio。"
        case .speechRecognizerUnavailable:
            return "请确认系统语言包已下载，或在网络可用时重试。"
        case .speechRecognitionFailed:
            return "识别超时或失败，请确认已授权语音识别，并在有网络时重试（首次可能需下载语言包）。"
        case .subtitleEmpty:
            return "请录制至少约 2 秒、并打开麦克风说几句话后再生成字幕。"
        case .saveTimedOut:
            return "系统录屏服务长时间没有响应，这次录制没能保存。请重新录制；如果反复出现，请重启 Demo Studio。"
        default:
            return nil
        }
    }
}
