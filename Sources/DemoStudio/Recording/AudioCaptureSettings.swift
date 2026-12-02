import Foundation

/// Which audio sources to bake into the recording, and how loud each one is.
///
/// Microphone gain sits a little above system audio so narration stays intelligible when
/// both are present; the values are fixed rather than exposed in the UI because the product
/// promise for Phase 3 is simply "both, with the mic slightly louder".
struct AudioCaptureSettings: Equatable {
    var captureMicrophone: Bool
    var captureSystemAudio: Bool

    /// Applied when both sources are mixed, and also when the mic is alone.
    /// Kept high enough that narration survives system-audio ducking and Speech recognition.
    static let microphoneGain: Float = 2.4
    /// Applied when both sources are mixed, and also when system audio is alone.
    static let systemAudioGain: Float = 0.75

    static let sampleRate: Double = 48_000
    static let channelCount: Int = 2
    static let aacBitRate: Int = 192_000

    static let `default` = AudioCaptureSettings(
        captureMicrophone: true,
        captureSystemAudio: true
    )

    var capturesAny: Bool { captureMicrophone || captureSystemAudio }
}
