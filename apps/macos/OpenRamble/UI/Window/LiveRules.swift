import CoreGraphics
import DictationCore
import Foundation

// What the page of a running recording says and where its parts stand. No view
// and no state of the app, so a test can ask for every case.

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

// MARK: - The field and its sun

enum LiveField {
    /// How tall the field is on a sheet. In a low window it gives way, so three
    /// lines of words always have room; a warning needs more.
    static func height(in sheet: CGFloat, hasTrouble: Bool) -> CGFloat {
        min(WindowSize.live, max(160, sheet - (hasTrouble ? 404 : 264)))
    }

    /// From one line of the words to the next.
    static let line: CGFloat = 43.5
    /// Over the first line that is whole. Its capitals begin ten points lower,
    /// where the fade ends.
    static let start: CGFloat = 18
    static let fade: CGFloat = start + 10
    /// Under the newest line.
    static let end: CGFloat = 15

    /// What stays free above the reeds, so that whole lines are in sight and
    /// the one that goes away at the top is under the fade. `height` is all the
    /// room of the words.
    static func rest(under height: CGFloat) -> CGFloat {
        let lines = height - start - end
        return lines < line ? 0 : lines.truncatingRemainder(dividingBy: line)
    }

    static func phase(_ meeting: AppState.MeetingState) -> ReedField.Phase {
        switch meeting {
        case .recording: .listening
        case .paused: .paused
        case .stopping: .writing
        // The microphone is not open yet, or not any more.
        case .starting, .idle: .resting
        }
    }

    /// A film of the screen may have no microphone. Then there is no red.
    static func hasSun(_ recording: MeetingRecordingMetadata?) -> Bool {
        guard let recording, recording.captureKind == .screen else { return true }
        return recording.screenOptions?.microphoneEnabled ?? true
    }
}

/// Where the reeds draw their sun, so that a button can lie exactly over it.
/// The numbers are those of `ReedField.drawSun`, and a test compares the two.
struct SunPlace: Equatable {
    let center: CGPoint
    let diameter: CGFloat

    init(in field: CGSize) {
        center = CGPoint(x: field.width * 0.5, y: field.height * 0.4)
        diameter = min(field.width * 0.8, field.height) * 0.145 * 2
    }
}
