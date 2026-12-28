import DictationCore
import Foundation

/// A single private run can try the installed English reader. No preference,
/// model file, permission, voice mark or recording is changed by this switch.
struct WhisperCameraTrial: Equatable, Sendable {
    enum Mode {
        case off, original, paired, strict
        var separates: Bool { self == .paired || self == .strict }
    }

    static func selected(in environment: [String: String]) -> Mode {
        guard environment["RAMBLE_WHISPER_CAMERA_PROFILE"] == "installed-145" else { return .off }
        switch environment["RAMBLE_WHISPER_SEPARATION"] {
        case nil: return .original
        case "paired": return .paired
        case "strict": return .strict
        default: return .off
        }
    }

    static var mode: Mode {
        #if os(macOS) && arch(arm64) && RAMBLE_WHISPER_EYES_TRIAL
        selected(in: ProcessInfo.processInfo.environment)
        #else
        .off
        #endif
    }

    static var requested: Bool { mode != .off }

    static func recoverySelected(in environment: [String: String]) -> Bool {
        selected(in: environment) == .strict && environment["RAMBLE_WHISPER_RECOVERY"] == "1"
    }

    static var recoveryRequested: Bool {
        mode == .strict && recoverySelected(in: ProcessInfo.processInfo.environment)
    }

    // A new lesson or microphone cancels an answer already being read.
    private let device: String
    private let profileDate: Date
    private let spokenDate: Date
    private let whisperedDate: Date

    init?(device: String?, profile: VoiceLockProfile?) {
        guard let device, !device.isEmpty, let profile, profile.enrolledDeviceUID == device,
              profile.isReady, profile.embedding.contains(where: { $0 != 0 }),
              let spoken = profile.mark(in: .anchorClean), spoken.kind == .spoken,
              spoken.immutable, spoken.handicap == 0, spoken.voicedSeconds > 0,
              spoken.embedding.contains(where: { $0 != 0 }),
              let whisper = profile.mark(in: .whispered), whisper.kind == .whispered,
              whisper.handicap == VoiceLockGate.defaultWhisperedHandicap,
              whisper.voicedSeconds >= VoiceLockExtraMark.whispered.requiredSeconds,
              whisper.embedding.contains(where: { $0 != 0 }), whisper.embedding != spoken.embedding
        else { return nil }
        self.device = device
        profileDate = profile.updatedAt
        spokenDate = spoken.updatedAt
        whisperedDate = whisper.updatedAt
    }
}

extension AppState {
    /// Require both lessons on this microphone even if ordinary Voice Lock
    /// could borrow a profile from another device. Never request permission.
    var currentWhisperEnrollment: WhisperCameraTrial? {
        guard readsMyLips, isLipReadingSwitchActive, !isScreenRecordingUsingCamera,
              voiceLockEnabled, checksWordsTwice, cleansOtherVoices, writesEnglish,
              isVoiceSampleProven, diarizationModelState.isReady, transcriber?.hasEncoderHints == true,
              hasWhisperCameraPermissions, let device = activeVoiceLockDeviceUID else { return nil }
        return WhisperCameraTrial(
            device: device, profile: voiceLockProfiles[VoiceLockProfileStore.deviceKey(for: device)]
        )
    }
}
