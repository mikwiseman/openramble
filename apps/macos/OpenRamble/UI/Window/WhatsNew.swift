import DictationAudio
import DictationCore
import Foundation
import Observation

enum WhatsNew {
    static let key = "lastSeenReleaseMilestone"
    static let currentMilestone = ReleaseTry.latest
    static let pending = "pendingReleaseTries"
    static let usedLips = "hasUsedLipReading"
}

extension AppState {
    /// Commit the version and the list together. Dismissing one never acknowledges the rest.
    func evaluateWhatsNew(returning: Bool) {
        guard !checkedWhatsNew else { return }
        checkedWhatsNew = true
        let previous = defaults.string(forKey: WhatsNew.key)
        if let previous, ReleaseTry.isOlder(ReleaseTry.latest, than: previous) { return }
        let saved = defaults.stringArray(forKey: WhatsNew.pending) ?? []
        pendingTries = ReleaseTry.queue(from: previous, returning: returning, pending: saved.compactMap(ReleaseTry.init(rawValue:)))
        defaults.set(pendingTries.map(\.rawValue), forKey: WhatsNew.pending)
        defaults.set(ReleaseTry.latest, forKey: WhatsNew.key)
        if defaults.object(forKey: Self.lipReadingEnabledKey) != nil || whispersAndLips.looks > 0 {
            defaults.set(true, forKey: WhatsNew.usedLips)
        }
    }

    var canExplainLips: Bool {
        guard voicePack.isMacBook, lipReadingBuildEnabled, isDiarizationModelAvailable,
              voicePack.canHave(.lipReader), voicePack.canHave(.englishHelper),
              screenCameraPermission != .restricted, !hasUnreadableVoiceProfile else { return false }
        return hasCameraForTips()
    }

    var hasUsedLips: Bool {
        readsMyLips || defaults.bool(forKey: WhatsNew.usedLips) || whispersAndLips.looks > 0
    }

    func applies(_ feature: ReleaseTry) -> Bool {
        feature.applies(
            canTeach: isDiarizationModelAvailable && !knowsVoice && !hasUnreadableVoiceProfile
                && voiceOfferState.voice.notNowCount < VoiceOfferPolicy.maxNotNowDismissals,
            hasWhispered: !whispersAndLips.whispers.isEmpty || hasWhisperedVoiceMark,
            canOfferLips: feature == .lips && !hasUsedLips && L10n.shared.language == .english
                && voiceOfferState.lips.notNowCount < VoiceOfferPolicy.maxNotNowDismissals
                && !screenCameraPermission.needsSettings && canExplainLips,
            hasUsedScreen: (screenRecordingHint == .done && visibleTry != .screen) || screenRecordingHint == .showing
        )
    }

    /// A card that was actually seen stays for this visit. The next waits a full day,
    /// including across quitting, turning a feature on elsewhere or dismissing the card.
    var releaseToShow: ReleaseTry? {
        guard !isRecordingForVoiceOffer, !isVoiceUpgradeOfferPresented, !isScreenRecordingSetupPresented, !isSystemAudioIntroPresented,
              aroundFacts.isReady, isEngineReady || hasEngineBeenReady, shownHomeOffer == nil,
              windowNotices.onHome == nil, whisperGetsBetter == nil, russianGetsBetter == nil,
              screenRecordingHint != .showing else { return nil }
        if voiceOfferState.canSuggest(at: voiceOfferClock()) {
            guard screenRecordingHint != .pending else { return nil }
            return pendingTries.first(where: applies)
        }
        return visibleTry.flatMap { applies($0) ? $0 : nil }
    }

    func showedRelease(_ feature: ReleaseTry) {
        guard pendingTries.contains(feature), voiceOfferState.canSuggest(at: voiceOfferClock()) else { return }
        tried(feature)
        visibleTry = feature
        if feature == .screen { screenRecordingHint = .done }
        voiceOfferState.otherHintAt = voiceOfferClock()
    }

    func dismissWhatsNewCard() {
        if let feature = releaseToShow ?? visibleTry { showedRelease(feature) }
        visibleTry = nil
    }

    func tried(_ feature: ReleaseTry) {
        if visibleTry == feature { visibleTry = nil }
        guard pendingTries.contains(feature) else { return }
        pendingTries.removeAll { $0 == feature }
        defaults.set(pendingTries.map(\.rawValue), forKey: WhatsNew.pending)
    }

    var canShowScreenTip: Bool {
        guard !isRecordingForVoiceOffer, !isVoiceUpgradeOfferPresented else { return false }
        return screenRecordingHint == .showing || (screenRecordingHint == .pending && shownHomeOffer == nil
            && voiceOfferState.canSuggest(at: voiceOfferClock()))
    }

    func showedScreenTip() {
        guard screenRecordingHint == .pending, canShowScreenTip else { return }
        screenRecordingHint = .showing
        visibleTry = nil
        tried(.screen)
        voiceOfferState.otherHintAt = voiceOfferClock()
    }
}

// MARK: - Bounded local audio capture for in-setup try-it & live demos

/// Bounded 16 kHz mono microphone capture kept strictly in memory for live
/// onboarding and voice commands. Closes the microphone immediately
/// on `finish()`, `cancel()`, or view disappear; nothing is saved to disk.
final class LocalDemoAudioCapture: @unchecked Sendable {
    private static let queue = DispatchQueue(label: "is.waiwai.dictation.local-demo-capture")
    private let source: any MeetingAudioSource
    private let maxSeconds: Int
    private let lock = NSLock()
    private var samples: [Float] = []
    private var currentLoudness: Double = 0
    private var room = ReedWind()
    private var currentWind: Double = 0
    private var closed = false
    /// The microphone is open once its first sound is here. Set before it listens.
    var onFirstSound: (@Sendable () -> Void)?
    private let result = AsyncStream<[Float]>.makeStream(bufferingPolicy: .bufferingOldest(1))

    init(source: any MeetingAudioSource, maxSeconds: Int = 8) {
        self.source = source
        self.maxSeconds = max(1, maxSeconds)
    }

    var loudness: Double {
        lock.withLock { closed ? 0 : currentLoudness }
    }

    /// The same for the reeds, which a whisper bends too.
    var wind: Double {
        lock.withLock { closed ? 0 : currentWind }
    }

    func listen(permission: @escaping @Sendable () -> Bool) async -> [Float] {
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + .seconds(maxSeconds)) { [weak self] in
            self?.finish()
        }
        Self.queue.async { [self] in
            guard !lock.withLock({ closed }) else { return }
            guard permission() else { cancel(); return }
            guard !lock.withLock({ closed }) else { return }
            do {
                try source.start(
                    onBlock: { [weak self] in self?.add($0.samples) },
                    onFailure: { [weak self] _ in self?.cancel() }
                )
            } catch {
                cancel()
            }
        }
        var iterator = result.stream.makeAsyncIterator()
        return await iterator.next() ?? []
    }

    private func add(_ block: [Float]) {
        let (isFirst, full): (Bool, Bool) = lock.withLock {
            guard !closed else { return (false, false) }
            let limit = maxSeconds * 16_000
            let added = block.prefix(max(0, limit - samples.count)), isFirst = samples.isEmpty && !added.isEmpty
            samples.append(contentsOf: added)
            if !added.isEmpty {
                let sumSq = added.reduce(Float.zero) { $0 + $1 * $1 }
                let rms = (sumSq / Float(added.count)).squareRoot()
                let db = rms > 0 ? 20 * log10(Double(rms)) : -120
                currentLoudness = ReedField.loudness(decibels: db)
                currentWind = room.blow(decibels: db, for: Double(added.count) / 16_000)
            }
            return (isFirst, samples.count >= limit)
        }
        if isFirst { onFirstSound?() }
        if full { finish() }
    }

    func finish() {
        close(discard: false)
    }

    func cancel() {
        close(discard: true)
    }

    private func close(discard: Bool) {
        let audio: [Float]? = lock.withLock {
            guard !closed else { return nil }
            closed = true
            currentLoudness = 0
            defer { samples = [] }
            return discard ? [] : samples
        }
        guard let audio else { return }
        Self.queue.async { [source, result] in
            source.stop()
            result.continuation.yield(audio)
            result.continuation.finish()
        }
    }
}
