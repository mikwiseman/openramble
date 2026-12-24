import DictationCore
import Foundation
import LocalASR

/// Fallback joiner used only when the active recognizer does not expose
/// `LocalTranscriber`/`OreAdapter` inner steps (e.g. audio-only test doubles).
/// Always reports not-ready so today's text is kept unchanged.
struct UnavailableLipPieceJoiner: LipPieceJoining {
    var isReady: Bool { false }

    func joinPiece(_ request: LipPieceJoinRequest) async throws -> LipPieceJoinResult? {
        nil
    }
}

/// Hidden developer-only lip-reading wiring for `AppState` (REVIEW-1 #5).
///
/// Guarantees:
/// - Off and hidden by default (`lipReadingEnabled` defaults to `false`,
///   `lipReadingModelPath` defaults to `nil`, and Release builds compile with
///   `lipReadingBuildEnabled == false`).
/// - With the switch off or in a Release build, nothing runs, reads files,
///   queries camera TCC permissions, opens the camera, or allocates memory.
/// - No picture, crop, or score is ever written to disk or logged.
/// - Camera stops immediately on key-up, cancel, screen lock, Mac sleep, user
///   switch, recording start, and app quit.
extension AppState {
    /// Hidden switch: `defaults write is.waiwai.dictation.dev lipReadingEnabled -bool YES`.
    /// Off by default; ignored completely in Release builds.
    public static let lipReadingEnabledKey = "lipReadingEnabled"

    /// Local absolute developer path to the FLARE GGUF model file.
    /// Never accepts URLs or relative paths (`LipReadingPolicy.LocalModelPath`).
    public static let lipReadingModelPathKey = "lipReadingModelPath"

    /// Whether the hidden lip-reading switch is active in this build.
    /// Short-circuits before reading paths, touching disk, or allocating anything.
    var isLipReadingSwitchActive: Bool {
        guard lipReadingBuildEnabled else { return false }
        return defaults.bool(forKey: Self.lipReadingEnabledKey)
    }

    /// True whenever a screen recording (or its live camera preview panel) is
    /// currently using the camera, so lip reading must stay completely off
    /// (REVIEW-1 #15).
    var isScreenRecordingUsingCamera: Bool {
        if screenRecordingCapture != nil && (screenRecordingOptions.cameraEnabled || isCameraChanging) {
            return true
        }
        if isScreenRecordingSetupPresented && screenRecordingOptions.cameraEnabled {
            return true
        }
        return false
    }

    /// Evaluates the pure `LipReadingPolicy.Configuration` for this take.
    /// Does zero filesystem or TCC I/O when the switch is off, in Release, or
    /// while a screen recording already uses the camera.
    func lipReadingConfiguration() -> LipReadingPolicy.Configuration {
        guard lipReadingBuildEnabled else {
            return LipReadingPolicy.Configuration(
                isSwitchOn: false,
                developerModelPath: nil,
                isModelFilePresent: false,
                isPlatformSupported: false,
                isCameraBusyWithScreenRecording: false,
                deadline: lipReadingDeadline,
                allowLipsAloneWhenEarSilent: false
            )
        }
        guard defaults.bool(forKey: Self.lipReadingEnabledKey) else {
            return LipReadingPolicy.Configuration(
                isSwitchOn: false,
                developerModelPath: nil,
                isModelFilePresent: false,
                isPlatformSupported: true,
                isCameraBusyWithScreenRecording: false,
                deadline: lipReadingDeadline,
                allowLipsAloneWhenEarSilent: false
            )
        }
        let cameraBusy = isScreenRecordingUsingCamera
        guard !cameraBusy else {
            return LipReadingPolicy.Configuration(
                isSwitchOn: true,
                developerModelPath: nil,
                isModelFilePresent: false,
                isPlatformSupported: true,
                isCameraBusyWithScreenRecording: true,
                deadline: lipReadingDeadline,
                allowLipsAloneWhenEarSilent: false
            )
        }

        let rawPath = defaults.string(forKey: Self.lipReadingModelPathKey)
        let validatedPath = LipReadingPolicy.LocalModelPath(rawPath)
        let exists: Bool
        if let validatedPath {
            exists = FileManager.default.fileExists(atPath: validatedPath.path)
        } else {
            exists = false
        }
        return LipReadingPolicy.Configuration(
            isSwitchOn: true,
            developerModelPath: rawPath,
            isModelFilePresent: exists,
            isPlatformSupported: true,
            isCameraBusyWithScreenRecording: false,
            deadline: lipReadingDeadline,
            allowLipsAloneWhenEarSilent: false
        )
    }

    /// Builds the per-take `LipReadingSource` for `DictationController`, or `nil`
    /// whenever lip reading must not capture (switch off, Release build, missing
    /// or invalid developer model path).
    func lipReadingSource() -> LipReadingSource? {
        guard isLipReadingSwitchActive else { return nil }
        let config = lipReadingConfiguration()
        guard LipReadingPolicy.shouldCapture(config) == .capture,
              let modelPath = LipReadingPolicy.LocalModelPath(config.developerModelPath) else {
            return nil
        }

        let camera = resolvedLipCamera()
        let joiner = resolvedLipJoiner(for: modelPath)
        let coordinator = resolvedLipTakeCoordinator()
        let currentKeyboard = keyboardLanguages().current

        return LipReadingSource(
            config: config,
            camera: camera,
            joiner: joiner,
            acoustics: WhenToLook(),
            cropFinder: GridLipCropFinder(),
            keyboardLanguage: currentKeyboard,
            isEnglishDetector: lipReadingLanguageDetector,
            nowSeconds: lipReadingClock,
            useVoiceLock: isVoiceLockActive,
            coordinator: coordinator,
            feedCutsWhileRecording: true
        )
    }

    /// Immediately turns off the lip camera and discards any in-memory cuts
    /// (called on screen lock, display sleep, Mac sleep, user switch, and
    /// recording start). Safe no-op when the switch is off.
    func cancelLipCameraCapture() {
        controller?.cancelLipReadingCamera()
        lipCameraStorage?.cancelAll()
    }

    /// Synchronous camera shutdown during `applicationWillTerminate` so the
    /// hardware camera stops and any mapped lip-reader Metal session is
    /// released before process exit.
    func stopLipCameraForTermination() {
        controller?.cancelLipReadingCamera()
        if let concrete = lipCameraStorage as? LipCameraCapture {
            concrete.stopSynchronouslyForTermination()
        } else {
            lipCameraStorage?.cancelAll()
        }
        restLipJoiner()
        lipJoinerStorage = nil
    }

    /// Releases any mapped lip-reader GGUF and Metal scratch buffers when idle
    /// or quitting. Safe no-op when lip reading was never used.
    func restLipJoiner() {
        (lipJoinerStorage?.joiner as? any LipPieceJoinerResting)?.rest()
    }

    /// Nonisolated teardown helper invoked from `AppState.deinit`.
    nonisolated func cancelLipCameraOnDeinit() {
        lipCameraStorage?.cancelAll()
    }

    private func resolvedLipCamera() -> any LipCameraCapturing {
        if let existing = lipCameraStorage {
            return existing
        }
        let created = makeLipCamera?() ?? LipCameraCapture()
        lipCameraStorage = created
        return created
    }

    private func resolvedLipJoiner(for modelPath: LipReadingPolicy.LocalModelPath) -> any LipPieceJoining {
        if let cached = lipJoinerStorage, cached.path == modelPath.path {
            return cached.joiner
        }
        let created: any LipPieceJoining
        if let makeLipJoiner {
            created = makeLipJoiner(modelPath)
        } else if let localTranscriber = transcriber as? LocalTranscriber {
            created = makeOreLipPieceJoiner(
                modelPath: modelPath,
                transcriber: localTranscriber,
                speakerConditioning: { [weak self] samples in
                    await self?.prepareSpeakerConditioningForCurrentTake(samples: samples)
                }
            )
        } else {
            created = UnavailableLipPieceJoiner()
        }
        lipJoinerStorage = (modelPath.path, created)
        return created
    }

    private func resolvedLipTakeCoordinator() -> LipTakeCoordinator {
        if let existing = lipTakeCoordinatorStorage {
            return existing
        }
        let created = LipTakeCoordinator()
        lipTakeCoordinatorStorage = created
        return created
    }
}
