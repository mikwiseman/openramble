import DictationAudio
import DictationCore
import Foundation
import Observation

/// Versioned "What's New" rules for updating Mac users.
///
/// Fresh installs initialize `lastSeenReleaseMilestone` to `currentMilestone`
/// so new users finish setup and land on Home without being double-onboarded.
/// Updating users (`FirstRun.isOver` and stored milestone older than
/// `currentMilestone`) see one calm card on Home until they explicitly dismiss
/// it or open `WhatsNewSheet` — never on a timer.
enum WhatsNew {
    static let key = "lastSeenReleaseMilestone"
    static let currentMilestone = "0.75"
    /// The last one whose news are in the sheet. Whoever saw them has only the
    /// whisper left to find.
    static let sheetMilestone = "0.72"

    /// Hardware and language capabilities used to filter which release cards
    /// apply to this Mac.
    struct Context: Equatable, Sendable {
        var language: AppLanguage
        var canTellVoices: Bool
        var knowsVoice: Bool
        var voiceModelReady: Bool
        var speechModelReady: Bool
        var hasSystemAudio: Bool
        var hasMicrophone: Bool
        var canVisitCafe: Bool
        /// The languages whose better model can be had and isn't here yet.
        var models: [SecondEar.Language] = []
    }

    enum Feature: String, CaseIterable, Equatable, Hashable, Identifiable, Sendable {
        case englishModel
        case russianModel
        case cafeVoiceLock
        case sleepingGooseWhisper
        case voiceControls
        case voiceNoteVsMeeting

        var id: Self { self }

        init(_ model: SecondEar.Language) {
            self = switch model {
            case .english: .englishModel
            case .russian: .russianModel
            }
        }

        /// The language whose better model it is about. Its card has the switch itself.
        var model: SecondEar.Language? {
            switch self {
            case .englishModel: .english
            case .russianModel: .russian
            case .cafeVoiceLock, .sleepingGooseWhisper, .voiceControls, .voiceNoteVsMeeting: nil
            }
        }

        var symbol: String {
            switch self {
            case .englishModel, .russianModel: "text.badge.checkmark"
            case .cafeVoiceLock: "person.wave.2"
            case .sleepingGooseWhisper: "waveform"
            case .voiceControls: "command"
            case .voiceNoteVsMeeting: "record.circle"
            }
        }

        func title(language: AppLanguage = L10n.shared.language, hasSystemAudio: Bool = true) -> String {
            switch self {
            case .englishModel: SecondEarWords.title(for: [.english])
            case .russianModel: SecondEarWords.title(for: [.russian])
            case .cafeVoiceLock: L10n.mac("Café Voice Lock", language: language)
            case .sleepingGooseWhisper: L10n.mac("Sleeping Goose whisper check", language: language)
            case .voiceControls: L10n.mac("Voice controls", language: language)
            case .voiceNoteVsMeeting where !hasSystemAudio: L10n.tr("Voice note", language: language)
            case .voiceNoteVsMeeting: L10n.mac("Voice note or meeting", language: language)
            }
        }

        /// - Parameter hasSystemAudio: before macOS 14.2 nothing records this Mac's
        ///   sound, so nothing is said about a meeting there.
        func summary(language: AppLanguage = L10n.shared.language, hasSystemAudio: Bool = true) -> String {
            switch self {
            case .englishModel:
                SecondEarWords.writesEnglish
            case .russianModel:
                SecondEarWords.whatItDoes
            case .cafeVoiceLock:
                L10n.mac("Hear how Ramble keeps your voice and filters out a stranger talking beside you.", language: language)
            case .sleepingGooseWhisper:
                L10n.mac("Read one line aloud, then whisper it, and compare what Ramble hears.", language: language)
            case .voiceControls:
                L10n.mac("Open a local command sheet to jump to settings or switch who Ramble hears.", language: language)
            case .voiceNoteVsMeeting where !hasSystemAudio:
                L10n.mac(
                    "Press %@ or click Record. Starts right away.",
                    Self.isolatedShortcut("⌘N", language: language),
                    language: language
                )
            case .voiceNoteVsMeeting:
                L10n.mac(
                    "Press %@ for a voice note from your microphone only. Use the arrow beside Record for a meeting with this Mac’s sound.",
                    Self.isolatedShortcut("⌘N", language: language),
                    language: language
                )
            }
        }

        func shortcutBadge() -> String? {
            switch self {
            case .voiceControls: "⇧⌘K"
            case .voiceNoteVsMeeting: "⌘N"
            case .englishModel, .russianModel, .cafeVoiceLock, .sleepingGooseWhisper: nil
            }
        }

        static func isolatedShortcut(_ shortcut: String, language: AppLanguage) -> String {
            language.isRightToLeft ? "\u{2066}\(shortcut)\u{2069}" : shortcut
        }
    }

    /// Numeric dot-version comparison (`"0.69" < "0.70"`, `"0.70" == "0.70.0"`,
    /// `"0.100" > "0.70"`). Missing or empty strings are older than every milestone.
    static func isOlder(_ seen: String?, than current: String = currentMilestone) -> Bool {
        guard let seen, !seen.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return true
        }
        let lhs = numericComponents(of: seen)
        let rhs = numericComponents(of: current)
        guard !lhs.isEmpty, !rhs.isEmpty else { return seen < current }
        let count = max(lhs.count, rhs.count)
        for index in 0..<count {
            let left = index < lhs.count ? lhs[index] : 0
            let right = index < rhs.count ? rhs[index] : 0
            if left != right { return left < right }
        }
        return false
    }

    private static func numericComponents(of version: String) -> [Int] {
        let parts = version.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ".")
        guard !parts.isEmpty else { return [] }
        var numbers: [Int] = []
        numbers.reserveCapacity(parts.count)
        for part in parts {
            guard let value = Int(part) else { return [] }
            numbers.append(value)
        }
        return numbers
    }

    /// Hardware- and language-filtered features shown in `WhatsNewSheet`.
    static func features(for context: Context) -> [Feature] {
        var list = context.models.map(Feature.init)
        // The café speaks no Hebrew, see `canVisitCafe`.
        if context.canTellVoices, context.language != .hebrew {
            list.append(.cafeVoiceLock)
        }
        if GameRules.supports(context.language) {
            list.append(.sleepingGooseWhisper)
        }
        if VoiceControlSheet.menuTitle(for: context.language) != nil {
            list.append(.voiceControls)
        }
        list.append(.voiceNoteVsMeeting)
        return list
    }

    static func shouldOfferCard(
        lastSeen: String?,
        returning: Bool,
        features: [Feature],
        current: String = currentMilestone
    ) -> Bool {
        returning && !features.isEmpty && isOlder(lastSeen, than: current)
    }

    /// What the card on Home leads to.
    enum Offer: Equatable, Sendable {
        /// The whisper on the walk around Ramble, and the lips after it.
        case tryWhisper
        case sheet
    }

    /// One press into the thing itself, where this Mac can do it. The sheet is only for
    /// whoever hasn't seen it, and it stays in the Help menu.
    static func offer(lastSeen: String?, canWhisper: Bool, features: [Feature]) -> Offer? {
        guard isOlder(lastSeen) else { return nil }
        if canWhisper { return .tryWhisper }
        return isOlder(lastSeen, than: sheetMilestone) && !features.isEmpty ? .sheet : nil
    }

    /// The calm Home card steps aside while dictating, recording, or when a
    /// critical recovery card needs attention.
    static func cardVisible(
        isOffered: Bool,
        isTaking: Bool,
        isRecording: Bool,
        needsHelp: Bool
    ) -> Bool {
        isOffered && !isTaking && !isRecording && !needsHelp
    }

    static func cardSummary(for features: [Feature], language: AppLanguage = L10n.shared.language) -> String {
        if let first = features.first(where: { $0.model != nil }) { return first.summary(language: language) }
        if features.contains(.cafeVoiceLock), features.contains(.voiceControls) {
            return L10n.mac("Hear Voice Lock in a café, check a whisper, and try voice controls.", language: language)
        }
        return L10n.mac("Try what’s new in Ramble, right on this Mac.", language: language)
    }
}

extension AppState {
    var whatsNewContext: WhatsNew.Context {
        WhatsNew.Context(
            language: L10n.shared.language,
            canTellVoices: isDiarizationModelAvailable,
            knowsVoice: knowsVoice,
            voiceModelReady: diarizationModelState.isReady,
            speechModelReady: modelState.isReady,
            hasSystemAudio: systemAudioMode == .enabled,
            hasMicrophone: microphoneGranted,
            canVisitCafe: canVisitCafe,
            models: secondEars.shown.filter { !modelPlan(for: $0).asksBeforeOff }
        )
    }

    var whatsNewFeatures: [WhatsNew.Feature] {
        WhatsNew.features(for: whatsNewContext)
    }

    /// What the card on Home offers now, and nil where there is none.
    var whatsNewOffer: WhatsNew.Offer? {
        guard showsWhatsNewCard else { return nil }
        let facts = aroundFacts
        return WhatsNew.offer(
            lastSeen: defaults.string(forKey: WhatsNew.key), canWhisper: facts.isReady && facts.canWhisper,
            features: whatsNewFeatures
        )
    }

    /// Called once on launch from `isPastTheFirstRun()`.
    ///
    /// - Fresh install (`returning == false`): records `currentMilestone` immediately
    ///   so new users are not double-onboarded right after completing setup.
    /// - Updating user (`returning == true`): surfaces one calm Home card without
    ///   writing `lastSeenReleaseMilestone` yet — it persists only on explicit
    ///   dismiss or opening `WhatsNewSheet`.
    func evaluateWhatsNew(returning: Bool) {
        guard !checkedWhatsNew else { return }
        checkedWhatsNew = true
        if !returning {
            if WhatsNew.isOlder(defaults.string(forKey: WhatsNew.key)) {
                defaults.set(WhatsNew.currentMilestone, forKey: WhatsNew.key)
            }
            showsWhatsNewCard = false
            return
        }
        showsWhatsNewCard = WhatsNew.shouldOfferCard(
            lastSeen: defaults.string(forKey: WhatsNew.key),
            returning: true,
            features: whatsNewFeatures
        )
    }

    /// Persists `currentMilestone` (without overwriting a higher stored milestone
    /// if the user ever opens an older build) and clears the Home card.
    func markWhatsNewSeen() {
        if WhatsNew.isOlder(defaults.string(forKey: WhatsNew.key)) {
            defaults.set(WhatsNew.currentMilestone, forKey: WhatsNew.key)
        }
        showsWhatsNewCard = false
    }

    func dismissWhatsNewCard() {
        markWhatsNewSeen()
    }
}

// MARK: - Bounded local audio capture for in-setup try-it & live demos

/// Bounded 16 kHz mono microphone capture kept strictly in memory for live
/// onboarding and What's New demonstrations. Closes the microphone immediately
/// on `finish()`, `cancel()`, or view disappear; nothing is saved to disk.
final class LocalDemoAudioCapture: @unchecked Sendable {
    private static let queue = DispatchQueue(label: "is.waiwai.dictation.local-demo-capture")
    private let source: any MeetingAudioSource
    private let maxSeconds: Int
    private let lock = NSLock()
    private var samples: [Float] = []
    private var currentLoudness: Double = 0
    private var closed = false
    private let result = AsyncStream<[Float]>.makeStream(bufferingPolicy: .bufferingOldest(1))

    init(source: any MeetingAudioSource, maxSeconds: Int = 8) {
        self.source = source
        self.maxSeconds = max(1, maxSeconds)
    }

    var loudness: Double {
        lock.withLock { closed ? 0 : currentLoudness }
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
        let full: Bool = lock.withLock {
            guard !closed else { return false }
            let limit = maxSeconds * 16_000
            let added = block.prefix(max(0, limit - samples.count))
            samples.append(contentsOf: added)
            if !added.isEmpty {
                let sumSq = added.reduce(Float.zero) { $0 + $1 * $1 }
                let rms = (sumSq / Float(added.count)).squareRoot()
                let db = rms > 0 ? 20 * log10(Double(rms)) : -120
                currentLoudness = ReedField.loudness(decibels: db)
            }
            return samples.count >= limit
        }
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
