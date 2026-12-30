import CoreGraphics
import DictationCore
import Foundation

// What the page of a running recording says and where its parts stand. No view
// and no state of the app, so a test can ask for every case.

// MARK: - The voice as it comes

/// How large the red round the dot is. It hears as the small dictation window does, comes at once
/// and goes softly, and in silence nothing of it is seen.
struct GlowMotion: Equatable {
    /// At its loudest. The round end of the bar has room for no more.
    static let size: CGFloat = 32
    private static let strength = 0.28
    /// A little smaller than the dot, which hides it.
    private static let least = 0.45

    private var wind = ReedWind()
    /// From 0 for silence to 1.
    private(set) var shown = 0.0

    /// With Reduce Motion it stays as large as it is and only gets clearer.
    func scale(grows: Bool) -> Double { grows ? Self.least + (1 - Self.least) * shown : 1 }

    /// In a pause the dot is a ring, and nothing red may be left in it.
    func opacity(grows: Bool) -> Double { Self.strength * (grows ? min(1, shown * 5) : shown) }

    /// `peak` is the highest sample since it was asked last, and `nil` while nothing is recorded.
    mutating func hear(_ peak: Float?, for seconds: TimeInterval) {
        let passed = min(0.1, max(0, seconds))
        let loud = peak.map { wind.blow(peak: $0, for: passed) } ?? 0
        shown += (loud - shown) * (1 - exp(-passed / (loud > shown ? 0.05 : 0.2)))
        if loud == 0, shown < 0.01 { shown = 0 }
    }
}

// MARK: - The words as they come

/// The words of a running recording. The newest are in ink and the older ones
/// are quiet, so the eye finds the place where the words come in.
struct RunningWords: Equatable {
    /// One stretch of speech.
    struct Part: Equatable, Identifiable {
        let id: UUID
        let start: TimeInterval
        /// Who speaks, said only where the voice changes.
        let speaker: MeetingChannel?
        let quiet: String
        let fresh: String
        /// The sound is safe and its words are missing.
        let isFailed: Bool

        /// How many letters it has now.
        var length: Int { quiet.count + fresh.count }

        /// Its letters with the ones after the first `seen` apart, which are only just coming.
        func parted(after seen: Int) -> [(text: Substring, isFresh: Bool, isComing: Bool)] {
            let ofFresh = max(0, seen - quiet.count)
            return [
                (quiet.prefix(seen), false, false), (quiet.dropFirst(seen), false, true),
                (fresh.prefix(ofFresh), true, false), (fresh.dropFirst(ofFresh), true, true),
            ].filter { !$0.0.isEmpty }
        }
    }

    /// As many words as an eye takes in at once.
    static let freshWords = 9

    private(set) var parts: [Part] = []

    init() {}

    init(_ utterances: [MeetingUtterance], fresh: Int = Self.freshWords) {
        let spoken = utterances.sorted { $0.start < $1.start }
        // With one voice there is nobody to tell apart.
        let hasTwo = Set(spoken.map(\.channel)).count > 1
        var left = fresh
        var parts: [Part] = []
        for index in spoken.indices.reversed() {
            let one = spoken[index]
            let isNewVoice = index == 0 || spoken[index - 1].channel != one.channel
            let cut = one.isFailed ? (quiet: "", fresh: "", words: 0) : Self.cut(one.text, last: left)
            left -= cut.words
            parts.append(Part(
                id: one.id,
                start: one.start,
                speaker: hasTwo && isNewVoice ? one.channel : nil,
                quiet: cut.quiet,
                fresh: cut.fresh,
                isFailed: one.isFailed
            ))
        }
        self.parts = parts.reversed()
    }

    /// Splits off the last words. Reads only as far back as it must: a long
    /// stretch is not taken apart for its last nine words.
    static func cut(_ text: String, last count: Int) -> (quiet: String, fresh: String, words: Int) {
        guard count > 0 else { return (text, "", 0) }
        var words = 0
        var start = text.endIndex
        var index = text.endIndex
        var isInWord = false
        while index > text.startIndex {
            let before = text.index(before: index)
            if text[before].isWhitespace {
                if isInWord {
                    words += 1
                    start = index
                    isInWord = false
                    if words == count { break }
                }
            } else {
                isInWord = true
            }
            index = before
        }
        if isInWord {
            words += 1
            start = text.startIndex
        }
        return (String(text[..<start]), String(text[start...]), words)
    }
}

// MARK: - What is heard

/// The line over the words: which sounds this recording has.
enum LiveSound: Equatable {
    case paused
    case saving
    case microphone
    case microphoneAndMac
    case mac
    /// A film of the screen without any sound.
    case nothing

    init(meeting: AppState.MeetingState, microphone: MicrophoneHealth, mac: CaptureHealth) {
        switch meeting {
        case .paused: self = .paused
        case .stopping: self = .saving
        case .idle, .starting, .recording:
            // A sound that never came is not named, and the warning under the
            // line says why. One that went quiet is still being listened to.
            let hearsMac = Self.hears(mac)
            switch (Self.hears(microphone), hearsMac) {
            case (true, true): self = .microphoneAndMac
            case (true, false): self = .microphone
            case (false, true): self = .mac
            case (false, false): self = microphone == .idle ? .nothing : .microphone
            }
        }
    }

    private static func hears(_ microphone: MicrophoneHealth) -> Bool {
        switch microphone {
        case .verifying, .capturing, .wentSilent: true
        case .idle, .unheard, .unavailable: false
        }
    }

    private static func hears(_ mac: CaptureHealth) -> Bool {
        switch mac {
        case .verifying, .capturing, .wentSilent: true
        case .unsupported, .notRequested, .unheard, .unavailable: false
        }
    }

    /// "System default" is how a setting is called, and no microphone.
    static func name(of microphone: String?) -> String {
        guard let microphone, microphone != L10n.tr("System default") else { return L10n.tr("Microphone") }
        return microphone
    }

    func title(microphone: String) -> String {
        switch self {
        case .paused: L10n.tr("Paused")
        case .saving: L10n.tr("Saving")
        case .microphone: microphone
        case .microphoneAndMac: L10n.mac("%@ and this Mac’s sound", microphone)
        case .mac: L10n.mac("This Mac’s sound")
        case .nothing: L10n.mac("The screen, without sound")
        }
    }
}

/// A sound that is being lost, and what can be done about it.
struct LiveTrouble: Equatable, Identifiable {
    enum Source { case microphone, mac }

    let id: Source
    let title: String
    let detail: String?
    /// macOS keeps the Mac's sound from Ramble: its settings have the answer.
    let isPermission: Bool

    static func all(microphone: MicrophoneHealth, mac: CaptureHealth) -> [LiveTrouble] {
        var troubles: [LiveTrouble] = []
        if let title = microphone.title {
            troubles.append(LiveTrouble(id: .microphone, title: title, detail: microphone.detail, isPermission: false))
        }
        if let title = mac.title {
            let isPermission = if case .unheard = mac { true } else { false }
            troubles.append(LiveTrouble(id: .mac, title: title, detail: mac.detail, isPermission: isPermission))
        }
        return troubles
    }
}

enum TranscriptStatusPolicy {
    static let backlogVisibleAfter: TimeInterval = 3
}

/// Why the words are not here yet.
enum LiveDelay: Equatable {
    /// Writing stopped by itself. The person starts it again.
    case stopped
    case speechModel
    case dictation
    case behind(seconds: Int)

    init?(isPaused: Bool, isEngineReady: Bool, isDictating: Bool, backlog: TimeInterval) {
        if isPaused {
            self = .stopped
        } else if !isEngineReady {
            self = .speechModel
        } else if isDictating {
            self = .dictation
        } else if backlog >= TranscriptStatusPolicy.backlogVisibleAfter {
            self = .behind(seconds: Int(backlog.rounded()))
        } else {
            return nil
        }
    }

    var title: String {
        switch self {
        case .stopped: L10n.tr("Transcription paused.")
        case .speechModel: L10n.tr("Waiting for the speech model.")
        case .dictation: L10n.tr("Transcription paused while you dictate.")
        case let .behind(seconds): L10n.tr("Transcribing, about %@ seconds behind.", String(describing: seconds))
        }
    }
}

// MARK: - Where the words stand

enum LiveField {
    /// From one line of the words to the next.
    static let line: CGFloat = 43.5
    /// Over the first line that is whole. Its tallest letters begin five points lower, and the
    /// fade ends before them.
    static let start: CGFloat = 18
    static let fade: CGFloat = start + 4
    /// Under the newest line.
    static let end: CGFloat = 15

    /// What stays free under the words, so that whole lines are in sight and
    /// the one that goes away at the top is under the fade. `height` is all the
    /// room of the words.
    static func rest(under height: CGFloat) -> CGFloat {
        let lines = height - start - end
        return lines < line ? 0 : lines.truncatingRemainder(dividingBy: line)
    }
}
