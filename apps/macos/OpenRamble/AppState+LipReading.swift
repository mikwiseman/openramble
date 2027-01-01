import DictationCore
import Foundation
import LocalASR
import os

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

    /// Hidden switch for camera-free mark-anchored Voice Lock (`M_NoCam`):
    /// `defaults write is.waiwai.dictation.dev markAnchoredVoiceLockEnabled -bool YES`.
    /// Stays off by default (and ignored in Release builds) until the TS2 honest count passes.
    public static let markAnchoredVoiceLockEnabledKey = "markAnchoredVoiceLockEnabled"

    /// Local absolute developer path to the FLARE GGUF model file.
    /// Never accepts URLs or relative paths (`LipReadingPolicy.LocalModelPath`).
    public static let lipReadingModelPathKey = "lipReadingModelPath"

    /// Where somebody puts the lip reader by hand. It comes and goes with this one file:
    /// whoever deletes it there, or in Settings where Ramble downloaded it, has no camera any more.
    static let lipReaderFile = VoicePackStore.lipReaderFile
    /// What lets the English model see the lips while it listens (`LipListeners.seeing`), beside the lip reader.
    static let seeingLayersFile = VoicePackStore.seeingLayersFile

    private var installedLipReader: String? { paths.installedModel(at: Self.lipReaderFile) ?? downloaded(.lipReader) }

    /// Those that somebody has laid there come before the downloaded ones.
    var installedSeeingLayers: String? { paths.installedModel(at: Self.seeingLayersFile) ?? downloaded(.seeingLayers) }

    private func downloaded(_ item: VoiceBundleItem) -> String? {
        voicePack.readyFiles[item].flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0.path : nil }
    }

    /// The download that the switch waits for, so that its own row has the button.
    var lipReaderDownload: VoicePackRowPlan? {
        let summary = voicePack.summary
        guard readsMyLips, installedLipReader == nil, summary.showsQuietRow, summary.wanted.contains(.lipReader) else { return nil }
        return VoicePackRowPlan(summary)
    }

    // MARK: "Read my lips" with one click

    /// What the lips are read with, in the order in which it comes: the reader, and the
    /// better English, without which nobody asks them (`LipTeam`).
    private var missingLipsModels: [VoiceBundleItem] {
        var missing: [VoiceBundleItem] = []
        if installedLipReader == nil, voicePack.canHave(.lipReader) { missing.append(.lipReader) }
        if voicePack.readyFiles[.englishHelper] == nil, voicePack.canHave(.englishHelper) { missing.append(.englishHelper) }
        return missing
    }

    /// Count the same files in the row and in the question. During a download the
    /// denominator includes the first file even after it has landed.
    private var lipDownload: OneDownload {
        voicePack.download(of: missingLipsModels + voicePack.comesAlongWithTheLips)
    }

    var lipFilesForSwitch: SwitchMark.Files {
        if lipsAreReadyForTests == true { return .ready }
        let files = lipDownload
        if readsMyLips && files.isOnItsWay {
            let progress = fetchedForLips.isEmpty ? files : voicePack.download(of: fetchedForLips)
            if progress.isChecking { return .checking }
            if progress.isOnItsWay { return .coming(Int(100 * progress.fraction)) }
        }
        if files.missing > 0 { return .missing(files.missing) }
        return .ready
    }

    /// Only a download asks for confirmation. Neither teaching nor permission to
    /// learn follows from saying yes here.
    var lipsQuestion: LipsQuestion? {
        guard case let .missing(bytes) = lipFilesForSwitch else { return nil }
        return LipsQuestion(bytes: bytes, bringsOnlyMe: lipsRest)
    }

    /// Only a taught voice needs the lock. A whisper and a known mouth help later.
    func turnOnLips() -> WindowRequest? {
        guard !hasUnreadableVoiceProfile else { return .page(.teachVoice) }
        if knowsVoice && !isVoiceLockActive && writeOnlyMe(true) { return .page(.teachVoice) }
        lipsWereAskedFor = true
        let alreadyOn = readsMyLips
        readsMyLips = true
        if alreadyOn {
            switchOnWhatTheLipsNeed()
            askForLipsCamera()
        }
        fetchLipsModels()
        return nil
    }

    /// What is on its way only for the lips stops. What is here stays.
    func turnOffLips() {
        readsMyLips = false
        if installedLipReader == nil, voicePack.isOnItsWay(.lipReader) { voicePack.cancelInstall() }
        if fetchesEnglishForLips, voicePack.readyFiles[.englishHelper] == nil { voicePack.switchOff(.english) }
        voicePack.stopSeeingLayers()
        fetchesEnglishForLips = false
        fetchedForLips = []
        lipsWereAskedFor = false
    }

    static let lipsWereAskedForKey = "lipsWereAskedFor"

    /// Somebody turned them on here, with or without a voice that Ramble knows. A switch that is
    /// only left on from before is no word for a voice that is new (`saveVoice`). Kept, because
    /// their download can take longer than Ramble stays open.
    var lipsWereAskedFor: Bool {
        get { defaults.bool(forKey: Self.lipsWereAskedForKey) }
        set {
            if newValue { defaults.set(true, forKey: Self.lipsWereAskedForKey) } else { defaults.removeObject(forKey: Self.lipsWereAskedForKey) }
        }
    }

    /// Up to 0.76 the switch of the lips outlived the voice that was deleted. Without a voice
    /// they are off before anything looks at them, or macOS would ask for a camera that nobody
    /// uses. A file that can't be read may hold a voice.
    static func switchOffLipsLeftOn(in environment: AppEnvironment) {
        let defaults = environment.defaults
        guard environment.lipReadingBuildEnabled, defaults.bool(forKey: lipReadingEnabledKey), !defaults.bool(forKey: lipsWereAskedForKey),
              let support = try? environment.paths.support() else { return }
        let store = VoiceLockProfileStore(fileURL: support.appending(path: "voice-lock-profile.json"))
        if FileManager.default.fileExists(atPath: store.fileURL.path) {
            // An unfinished first lesson also left a readable file after Forget my voice.
            let voices = store.loadAll()
            guard !voices.isEmpty, !voices.values.contains(where: { $0.isReady }) else { return }
        }
        defaults.set(false, forKey: lipReadingEnabledKey)
    }

    func fetchLipsModels() {
        let missing = missingLipsModels
        fetchedForLips = missing
        if missing.contains(.lipReader) { voicePack.installMissing(only: [.lipReader]) }
        if missing.contains(.englishHelper), !voicePack.isOnItsWay(.englishHelper) {
            fetchesEnglishForLips = true
            switchOnModel(for: .english)
        }
        // Whoever has both models already gets only these.
        voicePack.fetchSeeingLayers()
    }

    /// What the card of the lips says under its name.
    var lipsHelp: LipsHelp {
        var facts = LipsHelp.Facts()
        facts.isOn = isLipReadingSwitchActive && !lipsRest
        guard facts.isOn else { return .nothing }
        facts.isCameraRefused = lacksLipsCamera
        // Both files are one bar, also when the first of them is here already.
        facts.download = voicePack.download(of: fetchedForLips.isEmpty ? missingLipsModels : fetchedForLips)
        facts.wasLate = lipsWereLate
        facts.isReady = lipsAreReady
        facts.asksToLearn = asksToLearnLips
        facts.missing = missingLips
        return LipsHelp(facts)
    }

    /// Local absolute developer path to the "Eyes" `.eyes` model file
    /// (`SPEC.md`). Optional when a sidecar `.eyes` file sits beside the active
    /// Voice 5.1 model inside `currentEngineDirectory`.
    public static let eyesModelPathKey = "eyesModelPath"

    /// User preference for "Learn my lips" (unset -> OFF until the person turns
    /// it on; stored `true` keeps its meaning while the camera row is on).
    public static let learnsYourLipsKey = "learnsYourLipsEnabled"

    /// Optional local absolute path override to the `ORMINE01` form file.
    /// When unset, probes beside `.eyes` and the active voice model directory.
    public static let lipLearningFormPathKey = "lipLearningFormPath"

    static let knowsYourMouthKey = "knowsYourMouth"

    /// Whether the hidden lip-reading switch is active in this build.
    /// Short-circuits before reading paths, touching disk, or allocating anything.
    var isLipReadingSwitchActive: Bool {
        guard lipReadingBuildEnabled else { return false }
        return defaults.bool(forKey: Self.lipReadingEnabledKey)
    }

    /// The lip reader only takes part in a whisper that is read twice, at which the MacBook
    /// aims and which the better English hears, too (`LipTeam`). So its switch turns these on,
    /// in rows where each can be turned off again. Whose voice counts stays the person's choice.
    func switchOnWhatTheLipsNeed() {
        guard isLipReadingSwitchActive, installedLipReader != nil else { return }
        checksWordsTwice = true
        // Written down also where "Only me" has turned it on: it has to stay without that.
        if EarlyAccess.isOffered { early.choices[Experiment.aimAtMe.id] = true }
    }

    /// The lips' own camera never asks macOS, so that no question comes up while
    /// somebody dictates. It is asked here, once the engine is there.
    func askForLipsCamera() {
        lipsCameraWaits = false
        // While they rest they need no camera. They ask when "Only me" brings them back.
        guard isLipReadingSwitchActive, !lipsRest else { return }
        switch LipsCamera(refreshScreenRecordingPermissions(), isDictating: dictationState != .idle) {
        case .ask: requestScreenCameraAccessForPreview()
        case .askLater: lipsCameraWaits = true
        case .ready, .refused: break
        }
    }

    /// The lips are switched on and may not see anything.
    var lacksLipsCamera: Bool {
        isLipReadingSwitchActive && LipsCamera(screenCameraPermission, isDictating: false) == .refused
    }

    /// What the row says then, and the way to System Settings.
    var lipsCameraRefusal: ScreenRecordingSetupIssue? {
        guard lacksLipsCamera else { return nil }
        return screenCameraPermission == .restricted ? .cameraRestricted : .cameraPermission
    }

    /// They wait for "Only me", because everyone is written. A voice that nobody taught holds them up no more.
    var lipsNeedVoiceLock: Bool {
        isLipReadingSwitchActive && installedLipReader != nil && lipsRest
    }

    /// What the row says when a file for it is missing, or the last whisper had to go in
    /// without them: everything goes on without the lips then, and nobody would know why.
    var missingLips: String? {
        guard isLipReadingSwitchActive else { return nil }
        guard installedLipReader == nil else {
            if lipsNeedVoiceLock { return ReadsMyLipsCopy.missing(HearsChoice.onlyMe.title()) }
            if secondEars.englishJudge == nil { return ReadsMyLipsCopy.missing(VoicePackRowPlan.itemName(.englishHelper)) }
            if !isTrying(.aimAtMe) { return ReadsMyLipsCopy.missing(Experiment.aimAtMe.title(nil)) }
            return lipsWereLate ? ReadsMyLipsCopy.tooBusy() : nil
        }
        let lips = VoicePackRowPlan.itemName(.lipReader)
        // Only where nobody can have it does the older reader of the mouth take its place.
        if voicePack.canHave(.lipReader) || voicePack.readyFiles[.lips] == nil { return ReadsMyLipsCopy.missing(lips) }
        guard secondEars.lacksEnglishEyes else { return nil }
        return ReadsMyLipsCopy.missing("\(lips) (\(VoicePackRowPlan.itemName(.englishHelper)))")
    }

    /// Why the lips had no say in the last dictation, where the person can change that. It
    /// stays until the next one, and without their reader there is none to wait for.
    var lipsObstacle: LipsReport.Obstacle? {
        guard isLipReadingSwitchActive else { return nil }
        guard installedLipReader != nil else { return voicePack.canHave(.lipReader) ? .noReader : nil }
        return lastLips?.obstacle
    }

    /// The lips have a say in the next whisper beside others: everything that they need
    /// is here and switched on.
    var lipsAreReady: Bool {
        if let lipsAreReadyForTests { return lipsAreReadyForTests }
        return isLipReadingSwitchActive && installedLipReader != nil && !lipsNeedVoiceLock
            && secondEars.englishJudge != nil && isTrying(.aimAtMe)
            && LipsCamera(screenCameraPermission, isDictating: false) == .ready
    }

    /// Somebody can whisper a sentence now and see what the lips did in it.
    var mayTryLips: Bool { modelState.isReady && microphoneGranted && accessibilityGranted && lipsAreReady }

    /// Whether the hidden camera-free mark-anchored Voice Lock switch is active.
    /// Stays off by default until the TS2 honest count passes.
    var isMarkAnchoredVoiceLockSwitchActive: Bool {
        guard lipReadingBuildEnabled else { return false }
        return defaults.bool(forKey: Self.markAnchoredVoiceLockEnabledKey)
    }

    /// Whether Settings and the Voice page show the "Read my lips" camera
    /// row: only where its file is here or can be downloaded. A switch that is
    /// on already always stays in sight, so that it can be turned off, and so does
    /// a known mouth, so that it can be forgotten.
    var showsReadsMyLipsSetting: Bool {
        guard lipReadingBuildEnabled else { return false }
        let ownFile = defaults.string(forKey: Self.eyesModelPathKey)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return readsMyLips || knowsYourMouth || voicePack.canHave(.lips) || voicePack.canHave(.lipReader)
            || learnsYourLipsSummary.hasAnyStoredSums || installedLipReader != nil || ownFile?.isEmpty == false
            || transcriber?.resolvedEyesModelPath != nil
    }

    /// Whether Settings shows the separate "Learn my lips" row directly under
    /// "Read my lips": only while the camera row is on, and only where the
    /// file is that lips are learned with. Without it the switch would do nothing.
    var showsLearnMyLipsSetting: Bool {
        lipReadingBuildEnabled && readsMyLips && resolvedLipLearningFormPath() != nil
    }

    /// Stored lip data must remain forgettable on its own even after the camera
    /// row, model, or build switch is gone.
    var showsForgetLearnedLipsSetting: Bool {
        !showsReadsMyLipsSetting && learnsYourLipsSummary.hasAnyStoredSums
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

        let rawPath = defaults.string(forKey: Self.lipReadingModelPathKey) ?? installedLipReader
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

    /// Evaluates the pure `EyesHintsPolicy.Configuration` for Eyes-for-Voice-5.1.
    ///
    /// Reuses the exact same hidden switch (`lipReadingEnabled`), Release build
    /// guard (`lipReadingBuildEnabled`), and screen-recording camera guard as
    /// `lipReadingConfiguration()`. When the active voice model has no `.orhint`
    /// hints file (`hasEncoderHints == false`), returns immediately with zero
    /// disk reads and never opens the camera.
    func eyesHintsConfiguration() -> EyesHintsPolicy.Configuration {
        guard lipReadingBuildEnabled else {
            return EyesHintsPolicy.Configuration(
                isSwitchOn: false,
                isPlatformSupported: false
            )
        }
        // The older reader was never tried without a voice that Ramble follows.
        guard defaults.bool(forKey: Self.lipReadingEnabledKey), lipsMaySeeForTests ?? isVoiceLockActive else {
            return EyesHintsPolicy.Configuration(
                isSwitchOn: false,
                isPlatformSupported: true
            )
        }
        // One camera, one reader. Where the lip reader is still missing, the older one
        // doesn't take its place: the camera would look as if the lips were read.
        guard installedLipReader == nil, !voicePack.canHave(.lipReader) else {
            return EyesHintsPolicy.Configuration(isSwitchOn: false, isPlatformSupported: true)
        }
        guard !isScreenRecordingUsingCamera else {
            return EyesHintsPolicy.Configuration(
                isSwitchOn: true,
                isPlatformSupported: true,
                isCameraBusyWithScreenRecording: true
            )
        }
        guard let transcriber,
              transcriber.hasEncoderHints,
              transcriber.encoderHintDimension > 0 else {
            return EyesHintsPolicy.Configuration(
                isSwitchOn: true,
                isPlatformSupported: true,
                isCameraBusyWithScreenRecording: false,
                modelHasEncoderHints: false,
                modelHintDimension: 0
            )
        }
        let resolvedPath = resolvedEyesModelPath()
        let validated = LipReadingPolicy.LocalModelPath(resolvedPath)
        let exists = validated.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        return EyesHintsPolicy.Configuration(
            isSwitchOn: true,
            isPlatformSupported: true,
            isCameraBusyWithScreenRecording: false,
            modelHasEncoderHints: true,
            modelHintDimension: transcriber.encoderHintDimension,
            eyesModelPath: resolvedPath,
            isEyesModelFilePresent: exists,
            keyUpWaitLimit: EyesHintsPolicy.defaultKeyUpWaitLimit
        )
    }

    /// Builds the per-take `EyesTakeSource` for `DictationController`, or `nil`
    /// whenever Eyes must not open the camera (switch off, Release build,
    /// camera busy, voice model without `.orhint`, or missing `.eyes` file).
    /// Reuses the single `LipCameraCapture` instance — never builds a second camera path.
    func eyesTakeSource() -> EyesTakeSource? {
        guard isLipReadingSwitchActive, cameraMayOpen, let transcriber else { return nil }
        let config = eyesHintsConfiguration()
        guard EyesHintsPolicy.shouldOpenCamera(config) == .capture,
              let shippedPath = LipReadingPolicy.LocalModelPath(config.eyesModelPath) else {
            return nil
        }
        let camera = resolvedLipCamera(for: .eyesHints)
        let offsetTracker = resolvedCameraOffsetTracker()
        let cameraClockOffset = currentCameraClockOffsetSeconds(using: offsetTracker)
        let learningConfig = lipLearningConfiguration()
        let requestedLesson = WhisperCameraTrial.requested ? nil : secondEars.experimentalPictures
        var englishHelper = secondEars.englishEyes(
            ifNeeded: writesEnglish && isVoiceSampleProven, lesson: requestedLesson
        )
        let pictureLesson = englishHelper == nil ? nil : requestedLesson
        #if arch(arm64) && RAMBLE_PAIRED_PICTURES_TRIAL
        if pictureLesson != nil, ProcessInfo.processInfo.environment["RAMBLE_ENGLISH_SILENCE"] == "review" {
            englishHelper?.reviewsSilence = true
        }
        if pictureLesson != nil, let enrolled = currentSpokenRecheck, let local = transcriber as? LocalTranscriber {
            englishHelper?.recheck = local.mixedMouthCheck { [weak self, weak local] in
                guard let self, let local else { return false }
                return (self.transcriber as? LocalTranscriber) === local && self.currentSpokenRecheck == enrolled
            }
        }
        #endif
        if englishHelper != nil, WhisperCameraTrial.requested,
           let enrollment = currentWhisperEnrollment,
           let teacher = secondEars.installedWhisperTeacher(eyes: shippedPath) {
            let mode = WhisperCameraTrial.mode
            let local = transcriber as? LocalTranscriber
            let check = mode.separates ? local?.whisperSeparation(strict: mode == .strict) : nil
            // A missing reader cannot silently downgrade the requested check.
            if !mode.separates || check != nil {
                englishHelper?.whisperSeparation = check
                englishHelper?.refinesRecoveredWhispers = check != nil && WhisperCameraTrial.recoveryRequested
                englishHelper?.whisperPermission = { [weak self, weak local] in
                    guard let self, self.currentWhisperEnrollment == enrollment, teacher() else { return false }
                    guard let check else { return !mode.separates }
                    guard let local, (self.transcriber as? LocalTranscriber) === local else { return false }
                    return check.isCurrent()
                }
            }
        }
        let hasEnglishEyes = secondEars.hasEnglishEyes
        let captureForLearning: Bool
        let activeEyesPath: LipReadingPolicy.LocalModelPath
        if mayPersonalizeLips, learningConfig.isActive, let learner = resolvedLipLearner() {
            captureForLearning = true
            if !hasEnglishEyes, let camKey = activeLipLearningCameraKey,
               let personalPath = learner.personalEyesModelPath(cameraKey: camKey, mode: .normal) {
                activeEyesPath = personalPath
            } else {
                activeEyesPath = shippedPath
            }
        } else {
            captureForLearning = false
            activeEyesPath = shippedPath
        }
        // A reader prepared outside the app needs the same permission as a
        // learned map, even on a Mac without the file for making new maps.
        let useOwnFile = mayPersonalizeLips && activeEyesPath == shippedPath && !hasEnglishEyes
        let ownFolder = useOwnFile && finishDeletion(for: .forgetLips) ? try? paths.lipSums() : nil
        let revision = personalLipRevision
        let admitted = revision.withLock { $0 }
        let stillAllowed: @Sendable () -> Bool = { revision.withLock { $0 == admitted } }
        let syncScorer = resolvedLipSyncScorer()
        let makeLiveSync: (@Sendable (Double, Int) -> (any LiveMouthSyncRunning)?)? = syncScorer.map { scorer in
            { @Sendable offset, sr in scorer.makeLiveTake(cameraClockOffset: offset, sampleRate: sr) }
        }
        return EyesTakeSource(
            config: config,
            camera: camera,
            makeLiveEngine: {
                if stillAllowed() {
                    let path = ownFolder.flatMap {
                        OwnEyes.file(in: $0, madeFrom: shippedPath) { camera.isTheMacsOwn }
                    } ?? activeEyesPath
                    if path != shippedPath, stillAllowed(),
                       let own = transcriber.openEyesEngine(at: path), stillAllowed() { return own }
                }
                let primary = transcriber.openEyesEngine(at: shippedPath)
                guard let primary, let pictureLesson else { return primary }
                return pictureLesson.using(primary) ?? primary
            },
            nowSeconds: lipReadingClock,
            cameraClockOffset: cameraClockOffset,
            captureForLearning: captureForLearning,
            englishHelper: englishHelper,
            captureSyncFramesForOffset: offsetTracker != nil || syncScorer != nil,
            isEnglish: lipReadingLanguageDetector,
            mouthMatch: mouthMatch,
            makeLiveSync: makeLiveSync
        )
    }

    /// How well a mouth goes with a sound, as the numbers beside the camera's model
    /// have it. Without them nobody can say.
    var mouthMatch: @Sendable (_ samples: [Float], _ pictures: EyesLearningCapture) async -> Double? {
        { [weak self] samples, pictures in
            guard let scorer = await self?.resolvedLipSyncScorer() else { return nil }
            return await Task.detached(priority: .userInitiated) {
                scorer.score(samples: samples, sampleRate: EyesTakeTimeline.defaultSampleRate, capture: pictures)?.mouthMatchScore
            }.value
        }
    }

    /// Resolves the validated `.eyes` model path: prefers an explicit developer
    /// override, then the pair already validated against the loaded voice model
    /// by `OreAdapter` (beside the model or in `Models/Eyes/`), then a local
    /// `mouth.eyes` beside `currentEngineDirectory` or inside `paths.models()/Eyes`.
    private func resolvedEyesModelPath() -> String? {
        if let explicit = defaults.string(forKey: Self.eyesModelPathKey),
           !explicit.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return explicit
        }
        if let validated = transcriber?.resolvedEyesModelPath {
            return validated.path
        }
        if let managed = voicePack.readyFiles[.lips],
           FileManager.default.fileExists(atPath: managed.path) {
            return managed.path
        }
        let fm = FileManager.default
        var dirs: [URL] = []
        if let directory = currentEngineDirectory { dirs.append(directory) }
        if let modelsRoot = try? paths.models() {
            if let lipsManifest = try? ModelManifest.bundledLips(),
               let managedDir = ModelInstallLayout.readyEngineDirectory(manifests: [lipsManifest], root: modelsRoot) {
                dirs.append(managedDir)
            }
            dirs.append(modelsRoot.appending(path: "Eyes", directoryHint: .isDirectory))
            dirs.append(modelsRoot)
        }
        for dir in dirs {
            let canonical = dir.appending(path: OreAdapter.eyesModelFilename)
            if fm.fileExists(atPath: canonical.path) {
                return canonical.path
            }
        }
        return nil
    }

    /// Builds the per-take `LipReadingSource` for `DictationController`, or `nil`
    /// whenever lip reading must not capture (switch off, Release build, Eyes
    /// already active for this take, or missing/invalid developer model path).
    func lipReadingSource() -> LipReadingSource? {
        // The lips take part only in a whisper, and the aiming network says which take is one, also with one
        // microphone. While it is off, the row says so, and then the camera stays shut, too.
        // A line that is read from the screen only shows whose mouth it is (`ReadingLesson`). What
        // is said into another app while its page is open is none.
        let isRead = isReadingForLips && readingPad?.isEditorFocused == true
        guard isLipReadingSwitchActive, cameraMayOpen, isCameraAuthorized,
              isRead || !isReadingLines && lipsMaySee && isTrying(.aimAtMe) else { return nil }
        // Never run the legacy post-hoc lip reader when Eyes is active for the take.
        if EyesHintsPolicy.shouldOpenCamera(eyesHintsConfiguration()) == .capture { return nil }
        let config = lipReadingConfiguration()
        guard LipReadingPolicy.shouldCapture(config) == .capture,
              let modelPath = LipReadingPolicy.LocalModelPath(config.developerModelPath) else {
            return nil
        }

        let camera = lessonCamera(resolvedLipCamera(for: .legacyLipReader))
        let offsetTracker = resolvedCameraOffsetTracker()
        let cameraClockOffset = currentCameraClockOffsetSeconds(using: offsetTracker)
        let joiner = isRead ? UnavailableLipPieceJoiner() : resolvedLipJoiner(for: modelPath)
        let voiceMatcher = isRead ? nil : resolvedLipVoiceMatcher(for: modelPath)
        let coordinator = resolvedLipTakeCoordinator()
        let currentKeyboard = keyboardLanguages().current
        let noFaceVoiceProvider: (@Sendable ([Float], Int) async -> LipVoiceMatchGate.VoiceLikeness?)?
        if voiceMatcher != nil {
            noFaceVoiceProvider = { [weak self] samples, sampleRate in
                guard let self else { return nil }
                return await self.ownerVoiceLikenessForCurrentTake(samples: samples, sampleRate: sampleRate)
            }
        } else {
            noFaceVoiceProvider = nil
        }

        var source = LipReadingSource(
            config: config,
            camera: camera,
            joiner: joiner,
            acoustics: WhenToLook(),
            cropFinder: GridLipCropFinder(cameraClockOffset: cameraClockOffset),
            keyboardLanguage: currentKeyboard,
            isEnglishDetector: lipReadingLanguageDetector,
            nowSeconds: lipReadingClock,
            isVoiceLockOn: { [weak self] in self?.isVoiceLockActive ?? false },
            coordinator: coordinator,
            voiceMatcher: voiceMatcher,
            ownerVoiceProvider: noFaceVoiceProvider
        )
        // A line that is read into the lesson only shows whose mouth it is.
        if !isRead { source.russian = russianLips() }
        return source
    }

    /// Runs the frozen camera-free mark-anchored Voice Lock form (`M_NoCam`)
    /// without opening the camera or requiring a face. Returns `nil` whenever
    /// the hidden switch is off (default), Voice Lock is off, or the owner has
    /// no recorded enrollment mark — preserving today's text letter for letter.
    func filterVoiceLockWordsWithMarkAnchor(
        words: [ASRResult.Word],
        samples: [Float],
        sampleRate: Int = LipReadingCoordinator.defaultSampleRate
    ) async -> LipVoiceMatchGate.SeeingLockRule.WordFilterOutcome? {
        guard isMarkAnchoredVoiceLockSwitchActive, isVoiceLockActive, !words.isEmpty else {
            return nil
        }
        guard let ownerVoice = await ownerVoiceLikenessForCurrentTake(
            samples: samples,
            sampleRate: sampleRate
        ),
        ownerVoice.enrollmentLikeness != nil else {
            return nil
        }
        return LipVoiceMatchGate.SeeingLockRule.default.filterWords(
            words: words,
            ownerVoice: ownerVoice,
            signal: nil
        )
    }

    /// Immediately turns off the lip camera and discards any in-memory cuts
    /// (called on screen lock, display sleep, Mac sleep, user switch, and
    /// recording start). Safe no-op when the switch is off.
    func cancelLipCameraCapture() {
        interruptLipLearningForKeyDown()
        controller?.cancelLipReadingCamera()
        lipCameraStorage?.cancelAll()
    }

    /// Synchronous camera shutdown during `applicationWillTerminate` so the
    /// hardware camera stops and any mapped lip-reader Metal session is
    /// released before process exit.
    func stopLipCameraForTermination() {
        lipLearningPrepTask?.cancel()
        lipLearningPrepTask = nil
        lipLearnCoordinatorStorage?.shutdown()
        controller?.cancelLipReadingCamera()
        if let concrete = lipCameraStorage as? LipCameraCapture {
            concrete.stopSynchronouslyForTermination()
        } else {
            lipCameraStorage?.cancelAll()
        }
        restLipJoiner()
        lipJoinerStorage = nil
        lipVoiceMatcherStorage = nil
        lipLearnerStorage = nil
        lipLearnCoordinatorStorage = nil
        lipSyncScorerStorage = nil
        cameraOffsetTrackerStorage = nil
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

    private func resolvedLipCamera(for purpose: LipCameraCapture.CapturePurpose) -> any LipCameraCapturing {
        let camera: any LipCameraCapturing
        if let existing = lipCameraStorage {
            camera = existing
        } else {
            let created = makeLipCamera?() ?? LipCameraCapture()
            lipCameraStorage = created
            camera = created
        }
        if let concrete = camera as? LipCameraCapture {
            concrete.prepare(for: purpose)
        }
        return camera
    }

    func resolvedLipJoiner(for modelPath: LipReadingPolicy.LocalModelPath) -> any LipPieceJoining {
        if let cached = lipJoinerStorage, cached.path == modelPath.path {
            return cached.joiner
        }
        let created: any LipPieceJoining
        if let makeLipJoiner {
            created = makeLipJoiner(modelPath)
        } else if let localTranscriber = transcriber as? LocalTranscriber {
            created = makeOreLipPieceJoiner(
                modelPath: modelPath,
                personal: personalLips,
                transcriber: localTranscriber
            )
        } else {
            created = UnavailableLipPieceJoiner()
        }
        lipJoinerStorage = (modelPath.path, created)
        return created
    }

    /// Locates local `ore_sync` weights beside the lip reader's model file
    /// (nothing offered or downloaded) and builds `OreLipVoiceMatcher` wired to
    /// Voice Lock's owner marks (frozen mark-anchored `M_Cam`/`M_NoCam` when
    /// enrollment self-likeness was recorded; letter-for-letter today's words
    /// without a mark). Returns `nil` when no weights file sits beside the lip
    /// reader's path so behavior stays letter for letter as today.
    private func resolvedLipVoiceMatcher(for modelPath: LipReadingPolicy.LocalModelPath) -> (any LipVoiceMatching)? {
        if let cached = lipVoiceMatcherStorage, cached.path == modelPath.path {
            return cached.matcher
        }
        let created: (any LipVoiceMatching)?
        if let makeLipVoiceMatcher {
            created = makeLipVoiceMatcher(modelPath)
        } else if let weightsPath = Self.existingSyncWeightsPath(beside: modelPath) {
            created = makeOreLipVoiceMatcher(
                weightsPath: weightsPath,
                ownerVoiceProvider: { [weak self] samples, sampleRate in
                    guard let self else { return nil }
                    return await self.ownerVoiceLikenessForCurrentTake(samples: samples, sampleRate: sampleRate)
                }
            )
        } else {
            created = nil
        }
        lipVoiceMatcherStorage = (modelPath.path, created)
        return created
    }

    static func existingSyncWeightsPath(beside modelPath: LipReadingPolicy.LocalModelPath) -> LipReadingPolicy.LocalModelPath? {
        let fm = FileManager.default
        for candidate in LipReadingPolicy.syncWeightsCandidates(beside: modelPath) {
            if fm.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        return nil
    }

    func resolvedLipTakeCoordinator() -> LipTakeCoordinator {
        if let existing = lipTakeCoordinatorStorage {
            return existing
        }
        let created = LipTakeCoordinator(knowsMouth: knowsYourMouth) { [weak self] _ in
            // "Forget" may come before this has its turn, so it asks what holds then.
            Task { @MainActor [weak self] in
                guard let self, let takes = self.lipTakeCoordinatorStorage else { return }
                self.knowsYourMouth = takes.remembersMouth
            }
        }
        lipTakeCoordinatorStorage = created
        return created
    }

    /// The next mouth in front of the camera has to prove itself again.
    func forgetYourMouth() {
        lipTakeCoordinatorStorage?.forgetMouth()
        knowsYourMouth = false
    }

    // MARK: - Personal Lip Learning (`ore_mine`)

    /// Pure policy configuration for "Learns your lips". Short-circuits with
    /// zero disk reads and zero allocations whenever the camera switch is off,
    /// the learn-lips switch is off, or lip reading is disabled in this build.
    func lipLearningConfiguration() -> LearnLipsPolicy.Configuration {
        guard lipReadingBuildEnabled else { return .off }
        let camOn = defaults.bool(forKey: Self.lipReadingEnabledKey)
        guard camOn else { return .off }
        let learnOn = LearnLipsPolicy.effectiveSwitchValue(
            cameraSwitchOn: camOn,
            userPreference: defaults.object(forKey: Self.learnsYourLipsKey) as? Bool
        )
        guard learnOn else {
            return LearnLipsPolicy.Configuration(
                isPlatformSupported: true,
                isCameraSwitchOn: true,
                isLearnLipsSwitchOn: false,
                isFormFilePresent: false
            )
        }
        let hasForm = resolvedLipLearningFormPath() != nil
        return LearnLipsPolicy.Configuration(
            isPlatformSupported: true,
            isCameraSwitchOn: true,
            isLearnLipsSwitchOn: true,
            isFormFilePresent: hasForm
        )
    }

    /// Looking at the current speaker is independent of saving a lesson.
    /// This also covers the learned delay between microphone and camera.
    var mayPersonalizeLips: Bool {
        readsMyLips && isLipReadingSwitchActive && learnsYourLipsEnabled
            && defaults.bool(forKey: Self.learnsYourLipsKey) && isVoiceLockActive
    }

    func lipLearningConsentChanged() {
        revokePersonalLipReading()
        interruptLipLearningForKeyDown()
        syncLipLearningRuntime()
    }

    private func revokePersonalLipReading() {
        // Revoke both queued and already-open readers. Audio keeps running.
        personalLipRevision.withLock { $0 &+= 1 }
        controller?.cancelLipReadingCamera()
        controller?.invalidateLipLearning()
    }

    /// Synchronizes encoder layer tapping, word certainty reporting, and the
    /// post-landing hook on `controller`. When the camera switch is off, zero
    /// tap overhead and `onTakeLandedForLearning == nil`.
    func syncLipLearningRuntime() {
        let config = lipLearningConfiguration()
        let offsetTracker = resolvedCameraOffsetTracker()
        guard mayPersonalizeLips, config.isActive, let learner = resolvedLipLearner() else {
            interruptLipLearningForKeyDown()
            transcriber?.setEncoderTapLayers([])
            if controller?.onTakeLandedForLearning != nil {
                Task { [weak self] in
                    guard let self, !self.mayPersonalizeLips || !self.lipLearningConfiguration().isActive else { return }
                    await self.transcriber?.setReportsCertainty(self.checksWordsTwice && self.secondEars.isAnyReady)
                }
            }
            if offsetTracker != nil {
                controller?.onTakeLandedForLearning = { [weak self] payload in
                    self?.handleTakeLandedForLipLearning(payload)
                }
            } else {
                controller?.onTakeLandedForLearning = nil
            }
            refreshLipLearningSummaryFromDiskIfNeeded()
            return
        }
        transcriber?.setEncoderTapLayers(learner.tapLayers)
        Task { [weak self] in
            guard let self, self.mayPersonalizeLips, self.lipLearningConfiguration().isActive else { return }
            await self.transcriber?.setReportsCertainty(true)
        }
        controller?.onTakeLandedForLearning = { [weak self] payload in
            self?.handleTakeLandedForLipLearning(payload)
        }
        refreshLipLearningSummaryFromDiskIfNeeded()
    }

    /// Synchronously halts any queued or running lesson when a dictation key
    /// goes down so the next dictation is never delayed.
    func interruptLipLearningForKeyDown() {
        lipLearningPrepTask?.cancel()
        lipLearningPrepTask = nil
        lipLearnCoordinatorStorage?.interruptForKeyDown()
    }

    /// Deletes everything in `LipSums` and in memory ("Forget" and "Delete all").
    /// Settings ask right after the click whether anything is left, so it is gone
    /// when this returns: a lesson under way stops first and cannot write it back.
    /// Whether nothing is left; if something is, the next start tries again.
    @discardableResult
    public func forgetLearnedLips(notifyOnFailure: Bool = true) -> Bool {
        forgetYourMouth()
        revokePersonalLipReading()
        lipLearningPrepTask?.cancel()
        lipLearningPrepTask = nil
        try? cameraOffsetTrackerStorage?.tracker.forgetAll()
        if let coordinator = lipLearnCoordinatorStorage {
            try? coordinator.forgetAllSynchronously()
        } else if let learner = lipLearnerStorage?.learner {
            try? learner.forgetAll()
        }
        // The folder holds nothing else, and an engine that was stopped while it
        // wrote its cache leaves a piece there that no list of names knows.
        lipLesson?.leave()
        lipLesson = nil
        if lipsMayLearn == true { lipsMayLearn = nil }
        let lesson = [personalLips?.root].compactMap(\.self)
        let isDone = (try? paths.lipSums()).map {
            delete(files: [], folders: [$0] + lesson, keys: [EverydayLips.lastKey], for: .forgetLips)
        } ?? false
        if !isDone {
            // Nothing may go on from what is still there.
            (lipLearnerStorage, lipLearnCoordinatorStorage, cameraOffsetTrackerStorage) = (nil, nil, nil)
            if notifyOnFailure { tellOfDeletion(.forgetLips) }
        }
        activeLipLearningCameraKey = nil
        activeLipCameraUID = nil
        refreshLipLearningSummaryFromDiskIfNeeded()
        return isDone
    }

    /// True whenever any file exists in `LipSums/` (`.ormsum`, `.eyes`, `.e1`,
    /// `camera_offsets.orso`, etc.) so both Forget and Delete all are offered.
    func hasAnyLipSumsFileOnDisk() -> Bool {
        guard let dir = try? paths.lipSums() else { return false }
        return OreLipLearner.hasAnyStoredFile(in: dir)
    }

    func refreshLipLearningSummaryFromDiskIfNeeded() {
        let anyOnDisk = hasAnyLipSumsFileOnDisk()
        // Pausing use of a personal map does not change its minutes or
        // remove the controls needed to erase it.
        let learner = lipLearnerStorage?.learner ?? (anyOnDisk ? resolvedLipLearner() : nil)
        let base = learner?.summary(forCameraKey: activeLipLearningCameraKey) ?? .empty
        learnsYourLipsSummary = LearnLipsSummary(
            learnedSeconds: base.learnedSeconds,
            isPersonalMapInUse: base.isPersonalMapInUse && mayPersonalizeLips && lipLearningConfiguration().isActive,
            hasAnyStoredSums: base.hasAnyStoredSums || anyOnDisk || personalLips?.isThere == true || (everydayLips?.minutes ?? 0) > 0
        )
    }

    func resolvedLipLearningFormPath() -> LipReadingPolicy.LocalModelPath? {
        if let explicit = defaults.string(forKey: Self.lipLearningFormPathKey),
           let validated = LipReadingPolicy.LocalModelPath(explicit),
           FileManager.default.fileExists(atPath: validated.path) {
            return validated
        }
        let eyesPath = resolvedEyesModelPath().flatMap { LipReadingPolicy.LocalModelPath($0) }
        return OreLipLearner.existingFormPath(
            beside: eyesPath,
            modelDirectory: currentEngineDirectory,
            modelsRoot: try? paths.models()
        )
    }

    private func resolvedLipLearner() -> (any LipMapAdapting)? {
        guard let formPath = resolvedLipLearningFormPath() else { return nil }
        if let cached = lipLearnerStorage, cached.path == formPath.path {
            return cached.learner
        }
        guard finishDeletion(for: .forgetLips), let sumsDir = try? paths.lipSums() else { return nil }
        let created: (any LipMapAdapting)?
        if let makeLipLearner {
            created = makeLipLearner(formPath, sumsDir)
        } else {
            let shippedEyes = resolvedEyesModelPath().flatMap { LipReadingPolicy.LocalModelPath($0) }
            created = OreLipLearner(
                formPath: formPath,
                shippedEyesPath: shippedEyes,
                storageDirectory: sumsDir
            )
        }
        guard let created else { return nil }
        lipLearnerStorage = (formPath.path, created)
        lipLearnCoordinatorStorage = LearnLipsCoordinator(adapter: created)
        return created
    }

    private func resolvedLipLearnCoordinator() -> LearnLipsCoordinator? {
        if let existing = lipLearnCoordinatorStorage { return existing }
        guard resolvedLipLearner() != nil else { return nil }
        return lipLearnCoordinatorStorage
    }

    private func resolvedLipSyncScorer() -> OreLipSyncScorer? {
        let anchorPath: LipReadingPolicy.LocalModelPath? =
            resolvedEyesModelPath().flatMap { LipReadingPolicy.LocalModelPath($0) }
            ?? defaults.string(forKey: Self.lipReadingModelPathKey).flatMap { LipReadingPolicy.LocalModelPath($0) }
        guard let anchorPath,
              let weightsPath = Self.existingSyncWeightsPath(beside: anchorPath) else {
            return nil
        }
        if let cached = lipSyncScorerStorage, cached.path == weightsPath.path {
            return cached.scorer
        }
        let scorer = OreLipSyncScorer(weightsPath: weightsPath)
        guard scorer.isAvailable else { return nil }
        lipSyncScorerStorage = (weightsPath.path, scorer)
        return scorer
    }

    /// Lazily resolves the per-(camera, microphone) offset tracker ONLY when
    /// the hidden camera switch is on and local `bt_sync.bin` weights exist.
    /// Zero disk I/O and zero allocations when the switch is off.
    private func resolvedCameraOffsetTracker() -> (any CameraOffsetTracking)? {
        guard mayPersonalizeLips else { return nil }
        let anchorPath: LipReadingPolicy.LocalModelPath? =
            resolvedEyesModelPath().flatMap { LipReadingPolicy.LocalModelPath($0) }
            ?? defaults.string(forKey: Self.lipReadingModelPathKey).flatMap { LipReadingPolicy.LocalModelPath($0) }
        guard let anchorPath,
              let weightsPath = Self.existingSyncWeightsPath(beside: anchorPath),
              finishDeletion(for: .forgetLips),
              let dir = try? paths.lipSums() else {
            return nil
        }
        if let cached = cameraOffsetTrackerStorage, cached.path == weightsPath.path {
            return cached.tracker
        }
        let tracker = OreCameraOffsetTracker(
            syncWeightsPath: weightsPath,
            storageDirectory: dir,
            now: lipLearningDateProvider
        )
        guard tracker.isAvailable else { return nil }
        cameraOffsetTrackerStorage = (weightsPath.path, tracker)
        return tracker
    }

    /// Snapshots the trusted camera-to-microphone offset ONCE before a take
    /// starts (never mutated mid-take). Returns `0` whenever the switch is off
    /// or the pair is not yet sure and steady.
    func currentCameraClockOffsetSeconds(using tracker: (any CameraOffsetTracking)? = nil) -> Double {
        guard mayPersonalizeLips else { return 0 }
        guard let activeTracker = tracker ?? resolvedCameraOffsetTracker() else { return 0 }
        let micUID = activeInputDeviceUID(preferredInputDeviceID)
        let snap = activeTracker.snapshot(cameraUID: activeLipCameraUID, microphoneUID: micUID)
        return CameraOffsetPolicy.appliedClockOffsetSeconds(
            isSwitchOn: true,
            isPlatformSupported: lipReadingBuildEnabled,
            snapshot: snap
        )
    }

    /// Updates the running per-(camera, mic) offset estimator AND evaluates
    /// lip-learning eligibility off the main thread AFTER text has landed and
    /// the controller is idle.
    func handleTakeLandedForLipLearning(_ payload: TakeLearningPayload) {
        let session = payload.sessionID
        guard let controller, controller.mayLearnLips(from: session),
              mayPersonalizeLips, payload.usedSpeakerConditioning, payload.isSingleSegment,
              dictationState == .idle else { return }

        if let camUID = payload.eyesCapture.cameraUID, !camUID.isEmpty {
            activeLipCameraUID = camUID
        }

        let offsetTracker = resolvedCameraOffsetTracker()
        let micUID = activeInputDeviceUID(preferredInputDeviceID)
        let config = lipLearningConfiguration()
        let canLearn = config.isActive && payload.engineRun != nil && transcriber != nil
        guard offsetTracker != nil || canLearn else { return }

        lipLearningPrepTask?.cancel()
        let syncOverride = lipLearningSyncScorer
        let syncScorer = (canLearn && syncOverride == nil) ? resolvedLipSyncScorer() : nil
        let dateDays = LearnLipsPolicy.utcCalendarDay(for: lipLearningDateProvider())
        let learnKey = Self.learnsYourLipsKey
        let buildEnabled = lipReadingBuildEnabled
        let enabledKey = Self.lipReadingEnabledKey
        nonisolated(unsafe) let defaultsRef = defaults
        let mayStoreOffset: @Sendable () -> Bool = { [weak controller] in
            buildEnabled && defaultsRef.bool(forKey: enabledKey) && defaultsRef.bool(forKey: learnKey)
                && controller?.mayLearnLips(from: session) == true
        }

        lipLearningPrepTask = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled, self.mayPersonalizeLips, self.dictationState == .idle else { return }
            let likeness = await self.ownerVoiceLikenessForCurrentTake(
                samples: payload.samples, sampleRate: payload.sampleRate
            )
            let policy = LearnLipsPolicy.Parameters.default
            guard !Task.isCancelled, self.mayPersonalizeLips, controller.mayLearnLips(from: session),
                  self.dictationState == .idle,
                  let owner = LearnLipsPolicy.ownerVoiceSummary(from: likeness),
                  !owner.hasOtherVoice, owner.fraction >= policy.minOwnerVoiceFraction,
                  owner.minLikeness >= policy.minOwnerVoiceLikeness else { return }

            // 1. Update running per-(camera, mic) offset off the main thread (< 15 ms),
            //    persisting `camera_offsets.orso` ONLY while the camera row stays on.
            if let offsetTracker, !payload.eyesCapture.syncFrames.isEmpty {
                await Task.detached(priority: .utility) {
                    _ = offsetTracker.observeAndPersist(
                        samples: payload.samples,
                        sampleRate: payload.sampleRate,
                        capture: payload.eyesCapture,
                        microphoneUID: micUID,
                        allowPersist: mayStoreOffset
                    )
                }.value
                guard !Task.isCancelled else { return }
                self.refreshLipLearningSummaryFromDiskIfNeeded()
                guard self.mayPersonalizeLips, controller.mayLearnLips(from: session),
                      self.dictationState == .idle else { return }
            }

            guard canLearn,
                  let engineRun = payload.engineRun,
                  let transcriber = self.transcriber,
                  let learner = self.resolvedLipLearner(),
                  let coordinator = self.resolvedLipLearnCoordinator() else {
                return
            }

            // An incomplete word score cannot authorize a map update.
            guard let confidence = LearnLipsPolicy.confidenceForLearning(payload.words) else { return }
            let analysis = await Task.detached(priority: .utility) { () -> (
                snrDB: Double,
                voicing: Double,
                hasSignal: Bool,
                syncAvailable: Bool,
                syncScore: Double?,
                syncCondition: LipReadingPolicy.AcousticCondition?
            ) in
                let acoustic = WhenToLook.measure(samples: payload.samples, sampleRate: payload.sampleRate)
                if let syncOverride {
                    let res = syncOverride(payload.samples, payload.sampleRate, payload.eyesCapture)
                    return (
                        acoustic.voiceOverRoomDB, acoustic.voicing, acoustic.hasSignal,
                        res != nil, res?.mouthMatchScore, res?.acousticCondition
                    )
                }
                if let syncScorer, syncScorer.isAvailable {
                    let res = syncScorer.score(
                        samples: payload.samples,
                        sampleRate: payload.sampleRate,
                        capture: payload.eyesCapture
                    )
                    return (
                        acoustic.voiceOverRoomDB, acoustic.voicing, acoustic.hasSignal,
                        true, res?.mouthMatchScore, res?.acousticCondition
                    )
                }
                return (acoustic.voiceOverRoomDB, acoustic.voicing, acoustic.hasSignal, false, nil, nil)
            }.value
            guard !Task.isCancelled, self.dictationState == .idle else { return }

            let signals = LearnLipsPolicy.TakeSignals(
                textLanded: true,
                cameraWasOnForTake: true,
                cameraUID: payload.eyesCapture.cameraUID,
                isSingleSegment: payload.isSingleSegment,
                hadTimeStretch: false,
                hasRawEyesVectors: payload.eyesCapture.totalSteps > 0
                    && payload.eyesCapture.halfInputDimension == learner.halfInputDimension,
                stepCount: payload.eyesCapture.totalSteps,
                seenStepCount: payload.eyesCapture.seenStepCount,
                totalSteps: payload.eyesCapture.totalSteps,
                voiceOverRoomDB: analysis.snrDB,
                voicing: analysis.voicing,
                hasAudioSignal: analysis.hasSignal,
                wordCount: payload.words.count,
                meanWordConfidence: confidence.mean,
                minWordConfidence: confidence.least,
                ownerVoiceFraction: owner.fraction,
                minOwnerVoiceLikeness: owner.minLikeness,
                strangerVoiceDetected: owner.hasOtherVoice,
                syncAvailable: analysis.syncAvailable,
                syncMouthMatchScore: analysis.syncScore,
                syncAcousticCondition: analysis.syncCondition
            )

            guard case let .teach(mode, cameraKey) = LearnLipsPolicy.shouldLearn(config: config, signals: signals) else {
                return
            }

            // Snapshot 1 or 2 encoder taps from the recognizer's last run WITHOUT running the encoder again.
            guard let taps = await transcriber.encoderTapFrames(run: engineRun),
                  taps.count == learner.tapLayers.count,
                  !Task.isCancelled, controller.mayLearnLips(from: session), self.mayPersonalizeLips,
                  self.dictationState == .idle else {
                return
            }

            // Align half-layer inputs h(t) and encoder taps using `audioStepShift - baseStep`.
            let aligned = Self.alignHalfInputsAndTaps(capture: payload.eyesCapture, taps: taps)
            guard aligned.stepCount > 0 else { return }

            let input = LearnLipsLessonInput(
                sessionID: payload.sessionID,
                engineRun: engineRun,
                cameraKey: cameraKey,
                mode: mode,
                halfInputs: aligned.halfInputs,
                halfInputDimension: payload.eyesCapture.halfInputDimension,
                stepCount: aligned.stepCount,
                seenMask: aligned.mask,
                encoderTaps: aligned.taps,
                dateDays: dateDays
            )

            coordinator.scheduleLesson(
                input,
                isEngineIdle: self.dictationState == .idle,
                isKeyDown: self.dictationState != .idle,
                isDictationActive: self.dictationState != .idle
            ) { [weak self] outcome in
                guard case .learned = outcome else { return }
                Task { @MainActor [weak self] in
                    guard let self, self.mayPersonalizeLips,
                          self.controller?.mayLearnLips(from: session) == true else { return }
                    self.activeLipLearningCameraKey = cameraKey
                    self.refreshLipLearningSummaryFromDiskIfNeeded()
                }
            }
        }
    }

    /// Aligns `"half"` input vectors `h` (anchored at `baseStep` with
    /// `audioStepShift`) with 1 or 2 recognizer encoder taps (starting at audio step 0).
    static func alignHalfInputsAndTaps(
        capture: EyesLearningCapture,
        taps: [EncoderTapFrames]
    ) -> (halfInputs: [Float], taps: [EncoderTapFrames], mask: [UInt8], stepCount: Int) {
        let d = capture.halfInputDimension
        guard d > 0, capture.totalSteps > 0, !taps.isEmpty else {
            return ([], [], [], 0)
        }
        let minTapFrames = taps.map(\.frameCount).min() ?? 0
        guard minTapFrames > 0 else { return ([], [], [], 0) }
        // Step `t` in audio/encoder taps corresponds to index `t + shift` in `capture.halfInputs`.
        let shift = capture.audioStepShift - capture.baseStep
        let yStart = max(0, -shift)
        let hStart = max(0, shift)
        let count = min(minTapFrames - yStart, capture.totalSteps - hStart)
        guard count > 0 else { return ([], [], [], 0) }

        let hSlice: [Float]
        let mSlice: [UInt8]
        if hStart == 0 && count == capture.totalSteps {
            hSlice = capture.halfInputs
            mSlice = capture.stepSeenMask
        } else {
            hSlice = Array(capture.halfInputs[(hStart * d)..<((hStart + count) * d)])
            mSlice = Array(capture.stepSeenMask[hStart..<(hStart + count)])
        }
        let alignedTaps: [EncoderTapFrames] = taps.map { tap in
            if yStart == 0 && count == tap.frameCount { return tap }
            let slice = Array(tap.frames[(yStart * tap.dim)..<((yStart + count) * tap.dim)])
            return EncoderTapFrames(frames: slice, frameCount: count, dim: tap.dim)
        }
        return (hSlice, alignedTaps, mSlice, count)
    }
}

/// What macOS says about the camera, for the lips.
enum LipsCamera: Equatable {
    case ready, ask, askLater, refused

    init(_ permission: Permissions.CaptureState, isDictating: Bool) {
        self = switch permission {
        case .granted: .ready
        case .notDetermined: isDictating ? .askLater : .ask
        case .denied, .restricted: .refused
        }
    }
}

#if arch(arm64) && RAMBLE_PAIRED_PICTURES_TRIAL
extension AppState {
    struct SpokenRecheck: Equatable {
        let device: String
        let profileDate: Date
        let lesson: EnglishPictureLesson
    }

    /// Already-authorized spoken audio, with no cross-microphone fallback.
    /// Recheck identity and both grants again at the point of insertion.
    var currentSpokenRecheck: SpokenRecheck? {
        guard ProcessInfo.processInfo.environment["RAMBLE_ENGLISH_RECHECK"] == "1",
              !WhisperCameraTrial.requested, let lesson = secondEars.experimentalPictures,
              readsMyLips, isLipReadingSwitchActive, !isScreenRecordingUsingCamera,
              voiceLockEnabled, checksWordsTwice, cleansOtherVoices, writesEnglish,
              isVoiceSampleProven, diarizationModelState.isReady, transcriber?.hasEncoderHints == true,
              hasWhisperCameraPermissions, let device = activeVoiceLockDeviceUID, !device.isEmpty,
              let profile = voiceLockProfiles[VoiceLockProfileStore.deviceKey(for: device)],
              profile.enrolledDeviceUID == device, profile.isReady,
              profile.embedding.count == 256, profile.embedding.allSatisfy(\.isFinite),
              profile.embedding.contains(where: { $0 != 0 }) else { return nil }
        return SpokenRecheck(device: device, profileDate: profile.updatedAt, lesson: lesson)
    }
}
#endif
