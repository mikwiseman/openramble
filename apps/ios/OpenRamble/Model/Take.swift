import DictationCore
import Foundation

/// One thing the person said, and what it became.
///
/// The audio is kept beside the text until the person deletes the take, so a
/// word the model misheard can be listened to, and a take that failed to be
/// written can be written again. Nothing about a take is ever dropped silently:
/// a recording whose writing was interrupted comes back as `.writing` on the
/// next launch and is written then.
struct Take: Codable, Identifiable, Equatable, Sendable {
    enum State: Codable, Equatable, Sendable {
        /// Recorded; the words are being written.
        case writing
        /// Written. `text` holds the words.
        case written
        /// The recording held no speech. Kept, so the person sees it happened.
        case silent
        /// Writing failed. The audio is kept, and writing can be tried again.
        case failed(String)
    }

    let id: UUID
    let recordedAt: Date
    var duration: TimeInterval
    var text: String
    var state: State
    /// The audio's file name inside the store's audio folder, if it is kept.
    var audioFileName: String?
    /// Where the take came from: the microphone, or a file the person opened.
    var source: Source
    /// Seconds from the end of the recording to the words: what the person
    /// waited.
    var writtenIn: TimeInterval?
    /// Optional on-device speaker diarization turns for multi-speaker takes.
    var speakerSegments: [DiarizationSegment]?
    /// A newly recorded continuation segment waiting to be written and merged
    /// onto this take. Kept on disk so quitting mid-continuation never loses audio.
    var pendingContinuation: PendingContinuation?

    struct PendingContinuation: Codable, Equatable, Sendable {
        var audioFileName: String
        var baseText: String
        var baseDuration: TimeInterval
        var voiceLockDeviceKey: String?
    }

    /// True for a take spoken into the dictation keyboard. Its words went
    /// where the person was typing, so they are not copied as well. Not a
    /// `Source`, so a build from before the keyboard could listen still reads
    /// the list.
    var fromKeyboard: Bool?

    /// True for a dictation from the watch, which waits for the words.
    var fromWatch: Bool?

    /// From when "Keep dictations" counts, if not from `recordedAt`. A clip
    /// from the watch can arrive days later: in the distant future until this
    /// iPhone has shown it, then that moment.
    var countsFrom: Date?

    /// Local profile key at capture. A later toggle or relaunch must not
    /// turn a protected recording into an unfiltered one.
    var voiceLockDeviceKey: String?

    /// Somebody talked here and Voice Lock refused them. A whisper, a breath and an empty room
    /// leave no words either, and "Your voice wasn't heard" would be a guess about them.
    /// Takes of before 1.15 don't know it, and keep the sentence they had.
    var isVoiceRefused: Bool?

    /// History can include another speaker. Never send that text to the
    /// keyboard or clipboard automatically, even after a retry or relaunch.
    /// Older takes have no recorded decision.
    var voiceLockSuppressed: Bool?

    /// True when Voice Lock left out part of another voice from this dictation.
    var voiceLockPartialFiltered: Bool?

    /// Shared rolling-ramble identifier grouping continued segments under one take.
    var rambleID: UUID?

    /// When a continuation segment was last appended (for the 45-min Rolling Ramble window).
    var lastAppendedAt: Date?

    /// Immutable rolling segments belonging to this take.
    var segments: [RambleSegment]?

    /// Timestamped Moment Flags dropped during live recording or review.
    var momentFlags: [MomentFlag]?

    /// Notes an earlier version let people write next to a take. They are
    /// kept and shown, and no longer written.
    var manualNotes: [ManualNoteBullet]?

    /// Optional shaped text layer (Two-Layer Ramble); `text` stays untouched Clean Verbatim.
    var shapedText: String?

    /// Identifier of the active `ShapeRecipe` used to produce `shapedText`.
    var shapeRecipeID: String?

    enum Source: String, Codable, Sendable {
        case microphone
        case file
    }

    init(
        id: UUID = UUID(),
        recordedAt: Date = .now,
        duration: TimeInterval,
        text: String = "",
        state: State = .writing,
        audioFileName: String? = nil,
        source: Source = .microphone,
        speakerSegments: [DiarizationSegment]? = nil,
        pendingContinuation: PendingContinuation? = nil
    ) {
        self.id = id
        self.recordedAt = recordedAt
        self.duration = duration
        self.text = text
        self.state = state
        self.audioFileName = audioFileName
        self.source = source
        self.speakerSegments = speakerSegments
        self.pendingContinuation = pendingContinuation
    }

    var hasWords: Bool {
        state == .written && !text.isEmpty
    }

    /// Its sound, or the sound of an addition, is still to be written.
    var lacksWords: Bool {
        if case .failed = state { return true }
        return state == .writing || pendingContinuation != nil
    }

    /// Voice Lock was on and heard nothing of its person here.
    var leftOutByLock: Bool {
        state == .silent && voiceLockDeviceKey != nil
    }

    /// What stands where the words would be when it has none.
    var wordlessTitle: String {
        guard leftOutByLock else { return String(localized: "No speech detected") }
        return isVoiceRefused != false
            ? String(localized: "Your voice wasn’t heard") : String(localized: "No words were heard in this recording.")
    }

    /// True when at least one Moment Flag is attached to this take.
    var hasFlags: Bool {
        !(momentFlags ?? []).isEmpty
    }

    /// Two-layer representation preserving untouched Clean Verbatim (`text`)
    /// alongside any locally shaped view.
    var shapedRamble: ShapedRamble {
        let recipe = shapeRecipeID.flatMap { id in
            ShapeRecipe.builtIn.first { $0.recipeID == id }
        }
        return ShapedRamble(
            original: text,
            shaped: shapedText,
            recipe: recipe
        )
    }

    /// From when "Keep dictations" counts: what was added to a dictation
    /// stays as long as a dictation of its own would.
    var agesFrom: Date {
        max(countsFrom ?? recordedAt, lastAppendedAt ?? recordedAt)
    }

    /// Latest activity timestamp used by `RollingRamblePolicy` (45-min window).
    var rollingUpdatedAt: Date {
        if let lastAppendedAt { return lastAppendedAt }
        return recordedAt.addingTimeInterval(max(0, duration))
    }
}
