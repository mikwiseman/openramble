import DictationCore
import Foundation

/// What is written on the capsule.
///
/// The capsule is the only feedback channel during dictation: the app has no
/// window of its own at that moment. Therefore its contents are collected as a
/// separate type and checked by the state table, not by looking at the screen.
///
/// A take has one compact shape, as wide while it gets ready and writes as while
/// it listens. Short waits at either end use only a sign, without a flash of text.
///
/// When the words cannot land the capsule grows into a panel to hold them, in
/// full, with the one action that works now. See `WaitingWords`. What else it
/// says at all, `NoticeTopic` decides.
struct OverlayContent: Equatable {
    /// What a notice is.
    enum Tone: Equatable {
        case info
        case warning
        case failure

        /// The sign colour this tone wears. Failure joins `.attention`
        /// deliberately: every failure here is recoverable by the
        /// never-silently-discard rule, so it is "needs you, work preserved",
        /// not a red that would cry wolf — red is your voice alone. The
        /// warning/failure difference survives in copy and announcement
        /// urgency. Information wears no sign.
        var colorRole: StatusColorRole? {
            switch self {
            case .info: return nil
            case .warning, .failure: return .attention
            }
        }
    }

    /// The take's one sign, in the same place for the whole take.
    enum Mark: Equatable {
        /// Grey voice sign: the key is down, the microphone is not live yet.
        case starting
        /// Red voice sign, moving: the microphone is capturing.
        case recording
        /// Red voice sign with the key let go, until it is pressed again; its
        /// key cap stands beside the clock as the way out.
        case handsFree
        /// Grey voice sign: the microphone has closed. Nine takes in ten end
        /// here, so no colour announces work that is over before it could be
        /// read.
        case closed
        /// The microphone takes longer than usual to open, or the speech model to load.
        case loading
        /// Writing has outlasted the short wait.
        case working

        var colorRole: StatusColorRole? { glyph.colorRole }

        /// The sign this state wears.
        var glyph: StateGlyph {
            switch self {
            case .starting, .closed, .loading: return .silent
            case .recording: return .listening
            case .handsFree: return .handsFree
            case .working: return .working
            }
        }
    }

    /// Words on the capsule, or `nil` during brief waits.
    var title: String?
    /// Notices only.
    var tone: Tone?
    /// Takes only.
    var mark: Mark?
    /// A shortcut to the entire panel for VoiceOver.
    ///
    /// The panel does not take focus on purpose - otherwise the insertion would break - that is
    /// by itself, a blind person does not get it in any way. The shortcut is needed for
    /// those who search for it with the VoiceOver cursor.
    var accessibilityLabel: String
    /// What VoiceOver hears on entering this state. `nil` - nothing.
    var voice: Voice?
    /// Words that could not land. The block grows to hold them.
    var waiting: WaitingWords?
    /// What an AI app asks. While somebody speaks, it is what they answer.
    var question: SpokenQuestion?
    /// How a waiting take ended, said once before the block leaves.
    var outcome: TakeOutcome?
    /// Live rolling transcript while speaking, when shown.
    var livePreview: String?
    /// When the pointer rests on the window while a setting hides live words,
    /// names what keeps them hidden instead of showing nothing.
    var liveWordsCover: LivePreviewCover? = nil
    /// Running elapsed timer (`M:SS`, or `H:MM:SS` at 1h+), shown cleanly once
    /// a take runs past `elapsedTimerThreshold` (10 seconds) so long takes sail
    /// past 10:00 with zero cap.
    var elapsedTimer: String?
    /// True while a hands-free ramble is paused via Spacebar.
    var isPaused: Bool = false
    /// How large the person wants the window while they speak. Takes only.
    var size = DictationOverlaySize.normal
    /// The person has not seen yet which key ends a take that runs with the key let go.
    var teachesFinishKey = false
    /// Nobody speaks: the window shows itself, because its size or its place
    /// was just changed.
    var isSample = false
    /// The switches this person has, on or off. The block shows them while the pointer rests on it,
    /// and VoiceOver finds them in every size.
    var switches: [SwitchMark] = []
    var showsSwitches = false
    /// The same width with a longer explanation, live words or a question.
    static let switchWidth: Double = 448
    /// The button under a notice ("Turn it up"), or `nil`.
    var noticeActionTitle: String? = nil

    /// Takes shorter than or equal to this show the sign and state alone;
    /// takes longer than this show the running `M:SS` timer.
    static let elapsedTimerThreshold: TimeInterval = 10

    /// Formats the running elapsed timer for takes exceeding `elapsedTimerThreshold`.
    static func formattedElapsedTimer(_ elapsed: TimeInterval) -> String? {
        guard elapsed > elapsedTimerThreshold else { return nil }
        return RecordingTime.clock(elapsed)
    }

    /// VoiceOver never speaks while the microphone is open: whatever it says
    /// then is played into that microphone and dictated. The moment it opens
    /// is a tone; words wait until it has closed.
    enum Voice: Equatable {
        case cue
        /// An urgent announcement interrupts what VoiceOver is currently reading.
        case speech(String, urgent: Bool)
    }

    /// Whether the title is the app's own short label, set in the label face,
    /// or a sentence, set in the system face.
    var titleIsLabel: Bool { title.map(Self.isLabel) ?? false }

    /// A label is at most four words and does not end a sentence.
    static func isLabel(_ text: String) -> Bool {
        text.split(separator: " ").count <= 4 && !text.hasSuffix(".")
    }

    /// The dictation key's cap: the way out of a take that runs with the key let go. The smaller
    /// sizes show it once.
    var showsKeyCap: Bool { mark == .handsFree && (size.saysWhatHappens || teachesFinishKey) }

    /// While the take is paused, the cap of the key that goes on. Without it
    /// only VoiceOver heard how.
    var resumeKey: String? { isPaused && size != .tiny ? L10n.tr("Space") : nil }

    /// A fixed width, or `nil` for the capsule, which is as wide as what it
    /// holds, between its least and greatest width. A sentence needs room to
    /// wrap, a live preview expands calmly to show rolling words, and waiting
    /// words need room to be read in full.
    var panelWidth: Double? {
        // One short sentence, about a switch: the capsule is as wide as it.
        if case .switched(_, hint: nil) = outcome { return nil }
        if let waiting { return waiting.isCopied ? 356 : 384 }
        if showsSwitches { return Self.switchWidth }
        if question != nil { return 384 }
        if let livePreview, !livePreview.isEmpty { return 360 }
        if liveWordsCover != nil { return 360 }
        if noticeActionTitle != nil { return 320 }
        if title != nil, !titleIsLabel { return 320 }
        return nil
    }

    /// More than a line: the capsule becomes a panel.
    var usesPanel: Bool { panelWidth != nil }

    /// Somebody speaks, or just did, and nothing else has to be said.
    var isTake: Bool { waiting == nil && outcome == nil && tone == nil && !isAsked }

    /// The question waits for its answer, and nobody speaks yet.
    var isAsked: Bool { question != nil && mark == nil }

    /// Something in it can be pressed.
    var hasButtons: Bool { waiting != nil || isAsked || noticeActionTitle != nil || outcome == .unsure }

    /// The one sign the capsule shows.
    var glyph: StateGlyph? {
        if let waiting { return waiting.glyph }
        if let outcome { return outcome.glyph }
        if let tone { return tone.colorRole == nil ? nil : .attention }
        return mark?.glyph
    }

    /// The microphone is open, which is the one thing that is red.
    var hearsYou: Bool { !isPaused && (mark == .recording || mark == .handsFree) }

    /// What the reeds do in this state. Nothing is heard before the microphone
    /// is open: they only grow.
    var reeds: ReedField.Phase {
        if isPaused { return .paused }
        if isSample { return .listening }
        switch mark {
        case .starting, .recording, .handsFree: return .listening
        case .closed, .loading, .working: return .writing
        case nil: return .resting
        }
    }

    /// Whether the block shows what the person said, or was asked. While it does, it is
    /// kept out of screen captures and recordings.
    var showsDictatedWords: Bool {
        if case .answered = outcome { return true }
        return waiting != nil || question != nil || !(livePreview ?? "").isEmpty
    }

    /// How long a state lasts before it earns a word or a spoken line.
    static let titleDelay: Duration = .milliseconds(500)

    /// - Parameters:
    ///   - hasLingered: the state has outlasted `titleDelay`.
    ///   - handsFreeFinishKey: the key that ends a hands-free take, while one
    ///     runs; `nil` while the key is held.
    ///   - teachesFinishKey: that key is shown in every size.
    ///   - waiting: words that could not land.
    ///   - asked: a question that waits.
    ///   - answered: the question that the running take answers.
    ///   - outcome: how a waiting take just ended.
    ///   - livePreview: live rolling words while speaking, or `nil`.
    ///   - key: the dictation key, as drawn and as spoken.
    ///   - size: how large the window is while somebody speaks.
    ///   - switches: the switches this Mac can have.
    static func make(
        state: DictationState,
        notice: DictationNotice?,
        elapsed: TimeInterval,
        isWaitingForEngine: Bool = false,
        hasLingered: Bool = false,
        handsFreeFinishKey: String? = nil,
        teachesFinishKey: Bool = false,
        waiting: WaitingWords? = nil,
        asked: SpokenQuestion? = nil,
        answered: SpokenQuestion? = nil,
        outcome: TakeOutcome? = nil,
        livePreview: String? = nil,
        alwaysShowsLivePreview: Bool = true,
        liveWordsCover: LivePreviewCover? = nil,
        key: DictationHotkey = SettingsDefaults.hotkey,
        isPaused: Bool = false,
        size: DictationOverlaySize = .normal,
        switches: [SwitchMark] = [],
        isPointedAt: Bool = false
    ) -> OverlayContent {
        // How the waiting ended is the last word on it.
        if let outcome {
            return OverlayContent(
                title: outcome.title,
                accessibilityLabel: outcome.message,
                voice: .speech(outcome.message, urgent: false),
                outcome: outcome
            )
        }

        // The message is more important than the state: it is shown instead.
        if let notice {
            return OverlayContent(
                title: isLabel(notice.message) ? LabelCase.text(notice.message) : notice.message,
                tone: tone(for: notice.kind),
                accessibilityLabel: notice.message,
                // The message comes exactly when something goes wrong.
                // Waiting for the end of someone else's phrase means saying too much
                //too late for this to be useful.
                voice: .speech(notice.message, urgent: notice.kind != .info),
                noticeActionTitle: notice.buttonTitle
            )
        }

        // Words wait only while nothing else is happening: a new take files
        // them in History before its microphone opens.
        if let waiting, state == .idle || state == .inserting {
            let label = waiting.accessibilityLabel(keyName: key.title, key: key.shortTitle)
            return OverlayContent(
                accessibilityLabel: label,
                // Copied words are already safe on the clipboard, so speak
                // calmly; uncopied words need immediate attention.
                voice: .speech(label, urgent: !waiting.isCopied),
                waiting: waiting
            )
        }

        if let asked {
            let label = [
                L10n.mac("%@ asks:", asked.name) + " " + asked.text, L10n.mac("Tap %@ to answer.", key.title),
            ].joined(separator: " ")
            return OverlayContent(accessibilityLabel: label, voice: .speech(label, urgent: false), question: asked)
        }

        let shownWords = LiveWordsShown.resolve(
            state: state,
            alwaysShows: alwaysShowsLivePreview,
            isPointedAt: isPointedAt,
            cover: liveWordsCover,
            words: livePreview
        )
        var content = take(
            state: state, elapsed: elapsed, isWaitingForEngine: isWaitingForEngine, hasLingered: hasLingered,
            handsFreeFinishKey: handsFreeFinishKey, livePreview: shownWords.words, isPaused: isPaused
        )
        content.liveWordsCover = shownWords.cover
        // They count while somebody speaks. Once the microphone has closed there is nothing to turn.
        if state == .listening {
            content.switches = switches
            content.showsSwitches = isPointedAt && !switches.isEmpty
        }
        content.teachesFinishKey = teachesFinishKey
        content.question = content.mark == nil ? nil : answered
        let size = isPointedAt && state == .listening ? DictationOverlaySize.normal : size
        content.size = size
        // The key does not fit into the smallest one.
        return content.inSize(size == .tiny && content.showsKeyCap ? .small : size)
    }

    /// The window with nobody speaking: the reeds in ink, because red says that
    /// the microphone is open.
    static func sample(in size: DictationOverlaySize) -> OverlayContent {
        OverlayContent(
            title: L10n.mac("Like this"), accessibilityLabel: L10n.mac("Like this"), isSample: true
        ).inSize(size)
    }

    /// The same in the size the person chose. Without words the reeds say it:
    /// red while the microphone is open, pale in a pause, and lying down as
    /// writing. VoiceOver hears the same in every size.
    private func inSize(_ size: DictationOverlaySize) -> OverlayContent {
        var content = self
        content.size = size
        if !size.saysWhatHappens {
            content.title = nil
            content.elapsedTimer = nil
        }
        return content
    }

    /// One dictation, from the key going down to its words.
    private static func take(
        state: DictationState,
        elapsed: TimeInterval,
        isWaitingForEngine: Bool,
        hasLingered: Bool,
        handsFreeFinishKey: String?,
        livePreview: String?,
        isPaused: Bool
    ) -> OverlayContent {
        switch state {
        case .idle:
            return OverlayContent(
                accessibilityLabel: L10n.tr("Not dictating"),
                // The panel is removed at this moment. Announcing “ready” into the void
                // no need: the person already heard that the dictation was over.
                voice: nil
            )

        case .preparing:
            // Said short, because the capsule is as wide as its longest word for the whole take.
            return OverlayContent(
                title: hasLingered ? LabelCase.text(L10n.tr("Getting ready")) : nil,
                mark: hasLingered ? .loading : .starting,
                accessibilityLabel: L10n.tr("Turning on the microphone"),
                // Said while the microphone opens, so it would be dictated.
                voice: nil
            )

        case .listening:
            let preview = livePreview?.trimmingCharacters(in: .whitespacesAndNewlines)
            let visiblePreview = (preview?.isEmpty == false) ? preview : nil
            let spokenDuration = elapsed >= 60 ? RecordingTime.spoken(elapsed) : spokenSeconds(elapsed)
            let timer = formattedElapsedTimer(elapsed)
            if isPaused {
                return OverlayContent(
                    title: L10n.tr("Paused"),
                    mark: .closed,
                    accessibilityLabel: L10n.tr("Paused, %@. Press Space to resume.", String(describing: spokenDuration)),
                    voice: nil,
                    livePreview: visiblePreview,
                    elapsedTimer: timer,
                    isPaused: true
                )
            }
            if let handsFreeFinishKey {
                // The key cap beside the clock is the way out, drawn: the key
                // the person just pressed twice, pressed once more. VoiceOver
                // reads it on demand: said aloud it would be said into the
                // open microphone.
                return OverlayContent(
                    title: L10n.tr("Listening"),
                    mark: .handsFree,
                    accessibilityLabel: L10n.tr(
                        "Listening hands-free, %@. Press %@ to finish.",
                        String(describing: spokenDuration),
                        handsFreeFinishKey
                    ),
                    voice: .cue,
                    livePreview: visiblePreview,
                    elapsedTimer: timer
                )
            }
            return OverlayContent(
                title: L10n.tr("Listening"),
                mark: .recording,
                accessibilityLabel: L10n.tr("Listening, %@.", String(describing: spokenDuration)),
                // The main cue throughout the application: without it, a blind
                // person does not know that the microphone is on.
                voice: .cue,
                livePreview: visiblePreview,
                elapsedTimer: timer
            )

        case .transcribing:
            let preview = livePreview?.trimmingCharacters(in: .whitespacesAndNewlines)
            let visiblePreview = (preview?.isEmpty == false) ? preview : nil
            // The words are safe either way, and the distinction is the
            // difference between a panel that is working and a panel that is
            // waiting. A model that has to be loaded costs seconds, and on a
            // short take there is no speech for that load to hide under, so
            // "writing" would spend the whole wait describing work that has
            // not started. Nothing is lost and nothing is at risk here — say
            // what is actually happening, and say it at once.
            if isWaitingForEngine {
                return OverlayContent(
                    title: LabelCase.text(L10n.tr("Getting ready")),
                    mark: .loading,
                    accessibilityLabel: L10n.tr("Recording stopped, waiting for the speech model to load")
                        + ". " + L10n.tr("Your words are waiting, not lost."),
                    voice: .speech(L10n.tr("Waiting for the speech model to load"), urgent: false),
                    livePreview: visiblePreview
                )
            }
            return OverlayContent(
                title: hasLingered ? LabelCase.text(L10n.mac("Writing")) : nil,
                mark: hasLingered ? .working : .closed,
                accessibilityLabel: L10n.tr("Listening stopped, writing"),
                voice: hasLingered ? .speech(L10n.tr("Writing it down"), urgent: false) : nil,
                // No clock: how long somebody spoke is no news once Ramble writes.
                livePreview: visiblePreview
            )

        case .inserting:
            return OverlayContent(
                accessibilityLabel: L10n.tr("Text inserted"),
                voice: nil
            )
        }
    }

    private static func tone(for kind: DictationNotice.Kind) -> Tone {
        switch kind {
        case .info: return .info
        case .warning: return .warning
        case .failure: return .failure
        }
    }

    /// The same number in words.
    ///
    /// "5 s" VoiceOver reads as "5 es". For the only sign that
    /// The recording is really going on, but that’s not enough.
    static func spokenSeconds(_ elapsed: TimeInterval) -> String {
        RecordingTime.spokenSeconds(elapsed)
    }
}

extension LivePreviewCover {
    /// One short line naming what keeps the words of a running dictation hidden.
    func explanation(language: AppLanguage? = nil) -> String {
        switch self {
        case .coveredText:
            L10n.tr("Words stay hidden while “%@” is on.", Setting.cover.title(language: language), language: language)
        case .voiceLock:
            L10n.tr("Words stay hidden while “%@” is on.", HearsChoice.onlyMe.title(language: language), language: language)
        }
    }
}
