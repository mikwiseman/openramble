import Foundation

/// The second recognizer where it writes English (`LeadingEnglish`): what a take
/// asks it, and what it needs for that. Whatever goes wrong on this way, a take
/// is written as it is without it.
public struct LeadingEnglishSource: Sendable {
    /// How much longer than for the first one's text a person waits at most. What
    /// isn't written by then is the first one's, piece by piece.
    public var patience: Duration = .milliseconds(350)
    /// When it listens for the person, where it has the lesson for that (`TaughtEnglish`).
    public enum Door: String, Sendable, CaseIterable {
        /// Where somebody else is the loudest, and where that may be, a second time:
        /// the rule up to build 141.
        case loudest
        /// Wherever somebody else is in the sound at all, and never a second time.
        /// Not in use before other people's takes have decided.
        case wide
        /// As `loudest`, but a second time also where it is sure whose voice is the
        /// loudest: strangers' words went in there, too. Not in use.
        case nearer
        /// The same for less: where a part of the take, read both ways while the
        /// person still speaks, has said that it is for him (`TaughtEnglish.Trial`), all
        /// of it is read once after the key, with the lesson. Of 57 such practice takes
        /// eight got another text than from `nearer`, and it was the better one.
        case early
        /// The same, and more where three microphones were aimed at the person: a text that
        /// says something else than the first one is written once more for the person, and
        /// that one is the take unless it is much shorter (`TaughtEnglish.saysEnough`). A take
        /// too long for two readings is written for the person at once where somebody else
        /// may be the loudest. On 50 practice sentences beside louder people half of the
        /// wrong words were gone, and where the person was the louder one nothing changed.
        case aimed
    }

    public var door = Door.aimed

    /// Whether three microphones were aimed at the person of this take.
    var isAimed = false
    /// Whether what it writes for the person counts for more than the first one's words.
    var trustsAim: Bool { isAimed && door == .aimed }

    /// Whom it listens for.
    public enum Person: Sendable, Equatable {
        /// What Voice Lock knows of the very samples that are read.
        case known(LeadingEarSource.Voice)
        /// Nobody has looked at the voices in them, and whoever reads them has that
        /// done, too, together with his own work. `mark` is the person's voice.
        case unseen(mark: [Float])
    }

    /// What it writes for a reader, without hesitations. `first` is what the first
    /// one wrote for the same samples, a help to read faster, or nothing where that
    /// isn't known yet. With a `person` it listens for that one alone.
    public typealias Reader = @Sendable (_ samples: [Float], _ first: String, _ person: Person?) async -> String?

    /// The longest take that is read a second time after the key, for the person: a longer
    /// one wasn't there in time, or came three tenths of a second later than before.
    static let readsTwice = 12 * 16_000

    private let reader: Reader
    private let whisperReader: Reader?
    /// Where a camera looks, too: the one with the mouth comes first.
    var reads: EnglishHelperReads?

    private func read(_ samples: [Float], _ first: String, _ person: Person?) async -> String? {
        guard let reads else { return await reader(samples, first, person) }
        guard reads.isOpen else { return nil }
        return await readAnyway(samples, first, person)
    }

    /// For whoever has asked the mouth already.
    func readAnyway(_ samples: [Float], _ first: String, _ person: Person?) async -> String? {
        guard let text = await reader(samples, first, person),
              !EnglishEyesRule.runaway(text, seconds: Double(samples.count) / 16_000) else { return nil }
        return text
    }

    private let ahead: @Sendable (_ samples: [Float], _ person: Person?) async -> Void
    private let whisperAhead: (@Sendable (_ samples: [Float], _ person: Person?) async -> Void)?
    /// What Voice Lock knows of a sound, where the second one has learned to use
    /// that (`TaughtEnglish`).
    let voice: LeadingEarSource.Listener?

    /// - Parameters:
    ///   - hearAhead: the part of `read` that needs nobody's words: called with the
    ///     same samples a moment before them, it makes `read` shorter by four fifths.
    ///   - voice: only where the lesson for the person's voice lies beside the second one.
    public init(
        voice: LeadingEarSource.Listener?,
        hearAhead: @escaping @Sendable (_ samples: [Float], _ person: Person?) async -> Void,
        readWhisper: Reader? = nil,
        hearAheadWhisper: (@Sendable (_ samples: [Float], _ person: Person?) async -> Void)? = nil,
        read: @escaping Reader
    ) {
        (reader, whisperReader, ahead, whisperAhead, self.voice) = (
            read, readWhisper, hearAhead, hearAheadWhisper, voice
        )
    }

    /// One that knows no voices.
    public init(
        hearAhead: @escaping @Sendable (_ samples: [Float]) async -> Void = { _ in },
        read: @escaping SecondEarSource.Reader
    ) {
        self.init(voice: nil, hearAhead: { samples, _ in await hearAhead(samples) }, read: { samples, first, _ in
            await read(samples, first)
        })
    }

    /// What it made of a sound, and what the Lock knew of the take, where it listened for the person.
    struct Reading: Sendable {
        let text: String?
        var voice: LeadingEarSource.Voice?
        var isFromMix = false
        /// A free reading may merit one more pass once the take's length is known.
        var unsure: LeadingEarSource.Voice?
        /// What the Lock already knew of the recorded take, whether read free or locked.
        var lock: [Float] = []
    }

    /// Where it has the lesson and somebody else is the loudest in the take, it
    /// listens for the person. Otherwise it writes what it hears, and of a short take
    /// once more for the person, where somebody else may be the loudest and that is
    /// another text than the first one's: then the nearer one of the two is the take.
    /// - Parameters:
    ///   - samples: what is read, half cleaned where somebody cleans the take.
    ///   - recorded: the same stretch as it was recorded.
    ///   - forHim: what a part of the take has said about that already.
    ///   - takeCount: the frozen sample count when a pause left off the quiet tail.
    ///   - meanwhile: gets the text for everybody before it listens once more.
    func reading(
        of samples: [Float], recorded: [Float], knowing first: String, firstWords: [ASRResult.Word] = [],
        forHim: Bool? = nil, takeCount: Int? = nil,
        knownVoice: LeadingEarSource.Voice?? = nil, isRecorded: Bool? = nil,
        meanwhile: (Reading) -> Void = { _ in }
    ) async -> Reading {
        let initial = await firstReading(
            of: samples, recorded: recorded, knowing: first, forHim: forHim,
            knownVoice: knownVoice, isRecorded: isRecorded
        )
        return await reconsider(
            initial, of: samples, recorded: recorded, knowing: first, firstWords: firstWords,
            takeCount: takeCount ?? samples.count, isRecorded: isRecorded, meanwhile: meanwhile
        )
    }

    fileprivate func firstReading(
        of samples: [Float], recorded: [Float], knowing first: String, forHim: Bool? = nil,
        knownVoice: LeadingEarSource.Voice?? = nil, isRecorded: Bool? = nil
    ) async -> Reading {
        // Nothing without the lesson, or where the Lock knows nobody.
        let voice: LeadingEarSource.Voice?
        if let knownVoice {
            voice = knownVoice
        } else {
            voice = await self.voice?(recorded)
        }
        guard !Task.isCancelled else { return Reading(text: nil) }
        let recordedAudio = isRecorded ?? (samples == recorded)
        if let voice, listensAtOnce(voice, in: samples) {
            return await locked(samples, knowing: first, voice, isRecorded: recordedAudio)
        }
        if let voice, forHim == true {
            // He was heard in the part. If he isn't in all of it, the lesson failed.
            let locked = await locked(samples, knowing: first, voice, isRecorded: recordedAudio)
            return locked.text.map(TaughtEnglish.hasWords) == true ? locked : Reading(text: nil)
        }
        let text = await read(samples, first, nil)
        return Reading(text: text, unsure: voice.flatMap { mayBeAnothers($0) ? $0 : nil }, lock: voice?.lock ?? [])
    }

    fileprivate func reconsider(
        _ free: Reading, of samples: [Float], recorded: [Float], knowing first: String,
        firstWords: [ASRResult.Word] = [], takeCount: Int, isRecorded: Bool? = nil,
        meanwhile: (Reading) -> Void
    ) async -> Reading {
        guard let voice = free.unsure, let text = free.text,
              // Longer, and he would wait for two readings of all of it: there only a part
              // that was read while he spoke can say that it is for him.
              takeCount <= Self.readsTwice,
              !Task.isCancelled else { return free }
        let keptWords = firstWords.isEmpty ? [] : TaughtEnglish.withoutClearStrangers(firstWords, lock: voice.lock)
        let allStrangers = !firstWords.isEmpty && keptWords.isEmpty
        let refFirst = (!firstWords.isEmpty && !keptWords.isEmpty) ? keptWords.map(\.text).joined(separator: " ") : first
        // A stranger's words make a take longer; where it is only misheard, as in a
        // cafe, listening for the person changes nothing. Where the Lock clearly marks
        // a stranger, even one or two extra words at the end merit a locked pass.
        let standard = TaughtEnglish.isFar(text, from: first)
            && (TaughtEnglish.isUnsure(voice) || door != .loudest && TaughtEnglish.saysMore(text, than: first))
        let clearStranger = TaughtEnglish.hasClearStranger(voice)
            && (allStrangers || TaughtEnglish.hasExtraWord(text, than: refFirst))
        let aimed = trustsAim && TaughtEnglish.isFar(text, from: first)
        guard standard || clearStranger || aimed else { return free }
        meanwhile(free)
        let locked = await locked(samples, knowing: first, voice, isRecorded: isRecorded ?? (samples == recorded))
        guard let lockedText = locked.text else { return free }
        if allStrangers, !TaughtEnglish.hasWords(lockedText) { return locked }
        if aimed, TaughtEnglish.saysEnough(lockedText, beside: first.split(whereSeparator: \.isWhitespace).map(String.init)) {
            return locked
        }
        if TaughtEnglish.isNearer(lockedText, than: text, to: refFirst) { return locked }
        if clearStranger {
            let tieRef: String
            if !keptWords.isEmpty {
                let lockedSet = Set(TaughtEnglish.collapsedKeys(of: lockedText))
                let filtered = keptWords.filter { word in
                    let keys = TaughtEnglish.keys(of: word.text)
                    if keys.allSatisfy(lockedSet.contains) { return true }
                    return !TaughtEnglish.hasLikelyStrangerVoice(word, lock: voice.lock)
                }
                tieRef = filtered.isEmpty ? refFirst : filtered.map(\.text).joined(separator: " ")
            } else {
                tieRef = refFirst
            }
            if TaughtEnglish.dropsExtra(lockedText, from: text, of: tieRef),
               TaughtEnglish.isNear(lockedText, to: tieRef.split(whereSeparator: \.isWhitespace).map(String.init)) {
                return locked
            }
        }
        return free
    }

    /// A piece of a longer take is written for everybody in it. The Lock measures how
    /// loud each voice is within the sound it is given: in practice takes read in
    /// pieces the person's first words went missing after a seam, and strangers' came in.
    func reading(ofPiece samples: [Float], knowing first: String) async -> String? {
        await read(samples, first, nil)
    }

    /// Whether it has the lesson for the person's voice.
    var followsVoices: Bool { voice != nil }

    /// A take that is known to be the person's whisper (`WhisperMode`), read for them
    /// alone: `voice` is what the Lock knows of these very samples by both marks.
    func reading(ofWhisper samples: [Float], by voice: LeadingEarSource.Voice, knowing first: String) async -> String? {
        guard let whisperReader else { return await readAnyway(samples, first, .known(voice)) }
        guard let text = await whisperReader(samples, first, .known(voice)),
              !EnglishEyesRule.runaway(text, seconds: Double(samples.count) / 16_000) else { return nil }
        return text
    }

    /// The half cleaned part of a take that goes on, read for everybody, and for the
    /// person, too, where that may be another text than the first one's.
    /// - Parameter first: what that one heard up to there, or nothing where it hasn't come so far.
    func trial(of samples: [Float], recorded: [Float], knowing first: String?) async -> TaughtEnglish.Trial? {
        guard let voice = await voice?(recorded), !Task.isCancelled,
              let free = await read(samples, first ?? "", nil), !Task.isCancelled else { return nil }
        if let first, TaughtEnglish.hasWords(first), !TaughtEnglish.isFar(free, from: first) {
            return .init(end: samples.count, free: free, forHim: nil)
        }
        guard let forHim = await read(samples, first ?? "", person(in: samples, voice, isRecorded: false)),
              !Task.isCancelled else { return nil }
        return .init(end: samples.count, free: free, forHim: forHim)
    }

    /// - Parameter begins: called when it begins to listen.
    func hearAhead(
        _ samples: [Float], recorded: [Float], forHim: Bool? = nil,
        knownVoice: LeadingEarSource.Voice?? = nil, isRecorded: Bool? = nil,
        isWhispered: Bool = false,
        begins: () -> Void = {}
    ) async {
        let voice: LeadingEarSource.Voice?
        if let knownVoice {
            voice = knownVoice
        } else {
            voice = await self.voice?(recorded)
        }
        guard !Task.isCancelled else { return }
        begins()
        // A whisper is read as it was recorded, and for the person (`reading(ofWhisper:)`).
        if let voice, WhisperMode.assess(hasWhisperedMark: true, steps: voice.whisperSteps).isActive {
            return await (whisperAhead ?? ahead)(recorded, .known(voice))
        }
        if isWhispered {
            return await (whisperAhead ?? ahead)(recorded, nil)
        }
        let recordedAudio = isRecorded ?? (samples == recorded)
        await ahead(samples, voice.flatMap {
            listensAtOnce($0, in: samples) || forHim == true ? person(in: samples, $0, isRecorded: recordedAudio) : nil
        })
    }

    private func listensAtOnce(_ voice: LeadingEarSource.Voice, in samples: [Float]) -> Bool {
        if trustsAim, samples.count > Self.readsTwice, TaughtEnglish.isUnsure(voice) { return true }
        return switch door {
        case .loudest, .nearer, .early, .aimed: TaughtEnglish.isStrangers(voice)
        case .wide: TaughtEnglish.hearsOthers(voice)
        }
    }

    /// Whether a text far from the first one's words is worth another reading, for the person.
    private func mayBeAnothers(_ voice: LeadingEarSource.Voice) -> Bool {
        switch door {
        case .loudest: TaughtEnglish.isUnsure(voice)
        case .wide: false
        case .nearer, .early, .aimed: TaughtEnglish.isLongEnough(voice)
        }
    }

    /// What the Lock knows of the recorded take says nothing about another sound.
    private func person(in samples: [Float], _ voice: LeadingEarSource.Voice, isRecorded: Bool) -> Person {
        isRecorded ? .known(voice) : .unseen(mark: voice.mark)
    }

    private func locked(
        _ samples: [Float], knowing first: String, _ voice: LeadingEarSource.Voice, isRecorded: Bool
    ) async -> Reading {
        let text = await read(samples, first, person(in: samples, voice, isRecorded: isRecorded))
        // Where it heard nobody, the voices in that very sound decide (`TaughtEnglish.isSomebodyElses`).
        guard !isRecorded, let text, !TaughtEnglish.hasWords(text) else {
            return Reading(text: text, voice: voice, lock: voice.lock)
        }
        let updated = await self.voice?(samples)
        return Reading(text: text, voice: updated, lock: updated?.lock ?? voice.lock)
    }
}

/// An English take, written by the second recognizer while the person still
/// speaks, so that about ten seconds are left when the key goes up, however long
/// the take is and whether anybody pauses in it.
///
/// It reads one piece at a time: up to a pause, once the first recognizer has
/// written enough up to there, and where nobody pauses, as in a noisy place, up to
/// the quietest place of the last seconds. The next one begins behind the last
/// sentence, or, where that is too long ago or the first one's words aren't known
/// yet, where this one ended.
///
/// A take that is short enough to be read whole is read so in every pause. Most
/// people pause before they let the key go, and then its text is there already, or
/// the longer part of the work is done, for which nobody's words are needed.
final class EarlyEnglish: @unchecked Sendable {
    /// What was heard up to a place of the take; nothing where the reading failed.
    struct Piece: Sendable {
        /// In samples of the take.
        let end: Int
        let text: String?
        let ending: LeadingEnglish.Border
        let isFromMix: Bool
    }

    private struct Whole {
        let samples: [Float]
        /// Where the last loud piece of it ends.
        let spoken: Int
        let said: String
        let reading: Task<LeadingEnglishSource.Reading, Never>
        var isDone = false
        var end: Int { samples.count }
    }

    /// The sound up to a short pause, once the second one has looked at it.
    private struct Ahead {
        let samples: [Float]
        /// Where the last loud piece of it ends.
        let spoken: Int
        let work: Task<Void, Never>
    }

    /// A pause of a fifth of a second: three of four takes end with one.
    static let pause = 3_200
    /// So much more sound is worth a reading in a pause.
    static let enough = 8 * 16_000
    /// The most that is read at once.
    static let longest = 16 * 16_000
    /// No cleaner is farther behind.
    private static let behind = 4 * 16_000

    var turn: TakeTurn?
    private let source: LeadingEnglishSource
    private let isEnglish: @Sendable (_ text: String) -> Bool
    fileprivate let expectsEnglish: Bool

    private let lock = NSLock()
    /// The half cleaned sound of a stretch, where somebody cleans the take and has
    /// come that far.
    private var mix: (@Sendable (_ stretch: Range<Int>) async -> [Float]?)?
    /// Only this array is local to a window. All places, including those
    /// passed to the cleaner, stay on the clock of the take.
    private var sound: [Float] = []
    private var soundStart = 0
    private var heardCount: Int { soundStart + sound.count }
    private var retired = Hasher()
    var retainedSampleCount: Int { lock.withLock { sound.count } }
    private var quietest = QuietestPlace(longest: 10 * 16_000, reach: 4 * 16_000)
    /// The first one's words so far, up to where it has read, and where its last
    /// stretch began.
    private var words: [ASRResult.Word] = []
    private var known = 0
    private var stretch = 0
    /// Where the sound begins that isn't written for good.
    private var start = 0
    private var written: [Piece] = []
    private var open: Piece?
    private var reading: Task<Void, Never>?
    /// The take up to its last pause, and what the first one had heard by then.
    private var whole: Whole?
    /// Where the last loud piece ends, and what was looked at since.
    private var spoken = 0
    private var ahead: Ahead?
    private var isOver = false
    /// How to read the take, asked on what is there of it (from `LeadingEnglishSource.Door.early` on):
    /// first at six seconds and then every four, where a piece of the cleaned sound ends.
    private var trials: [TaughtEnglish.Trial] = []
    private var trying: Task<Void, Never>?
    private var nextTrial = 6 * 16_000
    private static let untilNextTrial = 4 * 16_000
    private var forHim: Bool?

    /// - Parameter expectsEnglish: whether a take of which nobody knows a word yet is
    ///   taken for an English one. Otherwise nothing is done ahead for it.
    init(
        _ source: LeadingEnglishSource, expectsEnglish: Bool = true,
        isEnglish: @escaping @Sendable (_ text: String) -> Bool
    ) {
        self.source = source
        self.expectsEnglish = expectsEnglish
        self.isEnglish = isEnglish
    }

    func clean(with mix: @escaping @Sendable (_ stretch: Range<Int>) async -> [Float]?) {
        lock.withLock { self.mix = mix }
    }

    /// Every piece of the sound, in order.
    func hear(_ samples: [Float]) {
        let given: Ahead? = lock.withLock {
            guard !isOver else { return nil }
            // Allow bursts up to capture's five-minute PCM limit for a slow
            // reader. While waiting for a language keep only two pieces.
            // The rest can always be read from the frozen recording.
            let limit = !expectsEnglish && words.isEmpty ? 2 * Self.longest : 5 * 60 * 16_000
            guard sound.count + samples.count <= limit else { isOver = true; return nil }
            sound += samples
            quietest.hear(samples[...])
            next()
            tryBothWays()
            guard SpeechSegmenter.postCutPeak(in: samples, after: 0) < SpeechSegmenter.Parameters.defaultSpeechPeak else {
                defer { ahead = nil }
                spoken = heardCount
                return ahead
            }
            lookAhead()
            return nil
        }
        given?.work.cancel()
    }

    /// The first one has read a stretch, for good or up to a pause.
    func heard(_ result: ASRResult, in samples: [Float], baseOffset: Int) {
        lock.withLock {
            guard !isOver, baseOffset >= stretch else { return }
            let offset = Double(baseOffset) / 16_000
            words.removeAll { $0.start >= offset }
            words += result.words.map {
                .init(text: $0.text, start: $0.start + offset, end: $0.end + offset, confidence: $0.confidence)
            }
            (stretch, known) = (baseOffset, baseOffset + samples.count)
            readWhole()
            next()
        }
    }

    /// The pause is over and the key still held. What is being read isn't the take,
    /// and the first one needs the graphics processor at the next pause.
    func goesOn() {
        let given: Whole? = lock.withLock {
            guard let whole, !whole.isDone else { return nil }
            self.whole = nil
            return whole
        }
        given?.reading.cancel()
    }

    /// The key is up: nothing more is begun, and what is being read goes on only
    /// where the take isn't read whole now, or nothing was said since. The look at the
    /// last pause goes on, too: that is the sound that will be written.
    /// - Parameter count: how long the finished take is. The key can overtake the live
    ///   sound, and what came of it so far would make a long take a short one.
    func takeIsOver(count: Int? = nil) {
        let given: [() -> Void] = lock.withLock {
            isOver = true
            var given: [() -> Void] = trying.map { [$0.cancel] } ?? []
            if let whole, soundStart > 0 || SpeechSegmenter.postCutPeak(in: sound, after: whole.end) >= SpeechSegmenter.Parameters.defaultSpeechPeak {
                given.append(whole.reading.cancel)
                self.whole = nil
            }
            if Double(count ?? heardCount) / 16_000 <= EnglishWriting.readsWhole, let reading { given.append(reading.cancel) }
            return given
        }
        given.forEach { $0() }
    }

    /// Key-up can overtake the live queue. A quiet tail that never came could be a
    /// word, so a pause stands for the take only where no more is missing than the
    /// last buffers, a tenth of a second.
    private func isDelivered(_ samples: [Float]) -> Bool { samples.count - heardCount <= 1_600 }

    /// Whether a word is over in a pause that begins at `spoken` and is quiet from
    /// there on. The first one ends the last word of a take late: in half of 137 practice
    /// takes a third of a second behind the last loud place, in the worst 0.6.
    static func isOver(_ word: ASRResult.Word, by spoken: Int) -> Bool {
        word.start * 16_000 < Double(spoken) && word.end * 16_000 <= Double(spoken + 16_000)
    }

    /// Whether nothing was said behind `end`, where a pause was read or looked at. A
    /// soft last word is quieter than speech, and the first one can miss it, too: then
    /// nobody would have heard it. The quiet began at `spoken`.
    private static func isQuiet(_ samples: [Float], after end: Int, since spoken: Int) -> Bool {
        SpeechSegmenter.postCutPeak(in: samples, after: end) < SpeechSegmenter.Parameters.defaultSpeechPeak
            && !SpeechSegmenter.standsOut(in: samples, after: end, since: spoken)
    }

    /// Whether the last of `words` was not among those of `before`: it is another word,
    /// or the same one once more, as in "five five".
    static func endsAnew(_ words: [String], since before: [String]) -> Bool {
        guard let last = words.last, let old = before.last else { return true }
        func times(_ words: some Sequence<String>) -> Int { words.count { TaughtEnglish.isSame($0, last) } }
        // At the end, too: an earlier one can have been corrected to another word.
        func atTheEnd(_ words: [String]) -> Int { times(words.reversed().prefix { TaughtEnglish.isSame($0, last) }) }
        return !TaughtEnglish.isSame(old, last) || times(words) > times(before) || atTheEnd(words) > atTheEnd(before)
    }

    /// The whole take as it was read in its last pause, where the first one has
    /// heard no word since. A take may end as another sound than the one that came
    /// in (three microphones joined), and then this isn't its text. Cancelling the
    /// caller stops the reading.
    func whole(
        of samples: [Float], saying first: String, firstWords: [ASRResult.Word] = [], last: ASRResult.Word? = nil,
        usingPause: (_ end: Int, _ spoken: Int) -> Void = { _, _ in },
        meanwhile: (LeadingEnglishSource.Reading) -> Void = { _ in }
    ) async -> LeadingEnglishSource.Reading? {
        guard let whole = lock.withLock({ !isOver || isDelivered(samples) ? whole : nil }),
              last.map({ Self.isOver($0, by: whole.spoken) }) ?? true, TaughtEnglish.isSame(whole.said, first),
              samples.starts(with: whole.samples), Self.isQuiet(samples, after: whole.end, since: whole.spoken)
        else { return nil }
        usingPause(whole.end, whole.spoken)
        let reading = await withTaskCancellationHandler { await whole.reading.value } onCancel: { whole.reading.cancel() }
        guard reading.text != nil else { return nil }
        return await source.reconsider(
            reading, of: whole.samples, recorded: whole.samples, knowing: first, firstWords: firstWords,
            takeCount: samples.count, meanwhile: meanwhile
        )
    }

    /// Whether what was read in the last pause is still the take, now that the first
    /// one has listened again. It may spell a word in another way: that is held against
    /// the text as always. But no word may be new at the end, or end after the pause.
    func isStillWhole(_ words: [ASRResult.Word]) -> Bool {
        guard let whole = lock.withLock({ whole }), let last = words.last else { return false }
        return Self.isOver(last, by: whole.spoken)
            && !Self.endsAnew(words.map(\.text), since: whole.said.split(whereSeparator: \.isWhitespace).map(String.init))
    }

    /// Whether the sound up to this pause was looked at.
    var hasLookedAhead: Bool { lock.withLock { ahead != nil } }

    /// Where the quiet of that pause begins.
    var quietBegins: Int? { lock.withLock { ahead?.spoken } }

    /// The part of the finished take that was looked at in its last pause, which is
    /// all of it where nothing was said since: nothing loud, and no word of the
    /// first one, whose last one is `last`.
    func lookedAhead(of samples: [Float], last: ASRResult.Word? = nil) -> [Float]? {
        guard let ahead = lock.withLock({ isDelivered(samples) ? ahead : nil }),
              last.map({ Self.isOver($0, by: ahead.spoken) }) ?? true,
              samples.starts(with: ahead.samples), Self.isQuiet(samples, after: ahead.samples.count, since: ahead.spoken)
        else { return nil }
        return ahead.samples
    }

    /// What is written of the take, once the piece that is being read is there.
    /// Cancelling the caller stops the reading.
    func finish() async -> [Piece] {
        let task = lock.withLock { isOver = true; return reading }
        await withTaskCancellationHandler { await task?.value } onCancel: { task?.cancel() }
        return pieces
    }

    /// The final microphone mix may replace the live channel.
    func matches(_ samples: [Float]) -> Bool {
        let (offset, prefix, live) = lock.withLock { (soundStart, retired, sound) }
        guard samples.count >= offset + live.count, samples.dropFirst(offset).starts(with: live) else { return false }
        guard offset > 0 else { return true }
        var check = Hasher()
        samples.prefix(offset).withUnsafeBytes { check.combine(bytes: $0) }
        return check.finalize() == prefix.finalize()
    }

    /// Whether any of the take is read already, or being read.
    var hasBegun: Bool { lock.withLock { reading != nil || open != nil || !written.isEmpty } }

    /// The same, or all of it was read in the last pause.
    var hasAnswer: Bool { hasBegun || lock.withLock { whole != nil } }

    /// Whether the finished take is to be read for the person alone, as far as a part
    /// of it could say. One part is enough: the words of others that went in there go
    /// in again with the whole take. The first answer stays: work has begun with it.
    /// - Parameter words: what the first one heard in the whole take, once it knows that.
    func prefersHim(knowing words: [ASRResult.Word]? = nil) -> Bool? {
        lock.withLock {
            guard forHim == nil, let last = trials.last, let words = words ?? (known >= last.end ? self.words : nil) else { return forHim }
            let answers = trials.compactMap { $0.prefersHim(words) }
            forHim = answers.isEmpty ? nil : answers.contains(true)
            return forHim
        }
    }

    /// How many parts of it were read both ways.
    var asked: Int { lock.withLock { trials.count } }

    /// What is written of it so far.
    var pieces: [Piece] { lock.withLock { written + [open].compactMap(\.self) } }

    /// - Parameter looksOn: the look at the last pause goes on, for whoever reads its sound.
    func cancel(looksOn: Bool = false) {
        let (reading, whole, ahead, trying) = lock.withLock {
            isOver = true
            return (self.reading, self.whole?.reading, looksOn ? nil : self.ahead?.work, self.trying)
        }
        reading?.cancel()
        trying?.cancel()
        whole?.cancel()
        ahead?.cancel()
    }

    /// Half cleaned, where somebody cleans the take. He is a few seconds behind the
    /// voice, and there is time for that until the key comes up.
    /// - Parameter waits: also where nobody has begun to clean the take yet.
    private func cleaned(_ piece: Range<Int>, waits: Bool = false) async -> [Float]? {
        guard let mix = lock.withLock({ mix }) else { return nil }
        if !waits { guard await mix(piece.lowerBound..<piece.lowerBound + 1_600) != nil else { return nil } }
        while !Task.isCancelled {
            if let mixed = await mix(piece) { return mixed.count == piece.count ? mixed : nil }
            guard lock.withLock({ !isOver && heardCount < piece.upperBound + Self.behind }) else { return nil }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return nil
    }

    // MARK: - With the lock held

    /// Not where somebody cleans the take: then the cleaned one is read.
    private func lookAhead() {
        guard turn?.hasCome != false, ahead == nil, spoken > 0, heardCount - spoken >= Self.pause,
              Double(heardCount) / 16_000 <= EnglishWriting.readsWhole,
              words.isEmpty ? expectsEnglish : isEnglish(words.map(\.text).joined(separator: " ")) else { return }
        ahead = Ahead(samples: sound, spoken: spoken, work: Task { [source, mix, sound] in
            guard await mix?(0..<1_600) == nil, !Task.isCancelled else { return }
            await source.hearAhead(sound, recorded: sound)
        })
    }

    /// Only where somebody else is heard: otherwise nobody cleans the take, and there is no question.
    private func tryBothWays() {
        guard source.door == .early || source.door == .aimed, !isOver, trying == nil, soundStart == 0, sound.count >= nextTrial,
              Double(nextTrial) / 16_000 <= EnglishWriting.readsWhole,
              words.isEmpty ? expectsEnglish : isEnglish(words.map(\.text).joined(separator: " ")),
              // That is known already.
              !trials.contains(where: { $0.end <= known && $0.prefersHim(words) == true }) else { return }
        let part = 0..<nextTrial, recorded = Array(sound[part])
        nextTrial += Self.untilNextTrial
        trying = Task { [source, turn] in
            do { try await turn?.wait() } catch { return }
            var trial: TaughtEnglish.Trial?
            if let samples = await cleaned(part, waits: true) {
                let first = lock.withLock { known >= part.upperBound ? heard(in: part).map(\.text).joined(separator: " ") : nil }
                trial = await source.trial(of: samples, recorded: recorded, knowing: first)
            }
            lock.withLock {
                trying = nil
                guard !Task.isCancelled, !isOver else { return }
                trial.map { trials.append($0) }
                tryBothWays()
            }
        }
    }

    /// Where somebody cleans the take, the cleaned one is read, and that isn't
    /// there before the key comes up.
    private func readWhole() {
        guard soundStart == 0, !words.isEmpty, known <= sound.count, Double(known) / 16_000 <= EnglishWriting.readsWhole else { return }
        let said = words.map(\.text).joined(separator: " ")
        guard isEnglish(said), whole.map({ !TaughtEnglish.isSame($0.said, said) }) ?? true else { return }
        // The first one reads a little further into the pause.
        let looked = ahead.flatMap { [words] ahead in
            ahead.samples.count <= known && words.last.map { Self.isOver($0, by: ahead.spoken) } == true ? ahead : nil
        }
        let samples = looked?.samples ?? Array(sound[0..<known])
        let end = samples.count
        let previous = whole?.reading
        whole = Whole(samples: samples, spoken: looked?.spoken ?? min(spoken, end), said: said, reading: Task { [source, mix] in
            previous?.cancel()
            guard !Task.isCancelled, await mix?(0..<1_600) == nil, !Task.isCancelled else { return .init(text: nil) }
            let reading = await source.firstReading(of: samples, recorded: samples, knowing: said)
            lock.withLock { if !Task.isCancelled, whole?.end == end, whole?.said == said { whole?.isDone = true } }
            return reading
        })
    }

    /// Keep the open sentence for the next reading. A short take can still
    /// be asked for in full. Remember the retired prefix for the mix check.
    private func dropWritten() {
        guard start > soundStart, Double(heardCount) / 16_000 > EnglishWriting.readsWhole else { return }
        let count = start - soundStart
        sound.prefix(count).withUnsafeBytes { retired.combine(bytes: $0) }
        sound = Array(sound.dropFirst(count))
        soundStart = start
    }

    private func next() {
        dropWritten()
        guard !isOver, reading == nil, !words.isEmpty || expectsEnglish else { return }
        let from = open?.end ?? start
        let end: Int
        if (Self.enough...Self.longest).contains(known - from) {
            end = known
        } else {
            quietest.paused(at: from)
            guard let place = quietest.ended() else { return }
            end = place.upperBound
        }
        guard end <= heardCount else { return }
        // Another language: today's way has the take, and nobody reads on.
        guard words.isEmpty || isEnglish(words.map(\.text).joined(separator: " ")) else { return isOver = true }
        if end - start > Self.longest, let open {
            written.append(Piece(end: open.end, text: open.text, ending: .cut, isFromMix: open.isFromMix))
            start = open.end
            dropWritten()
        }
        let piece = start..<end, samples = Array(sound[(start - soundStart)..<(end - soundStart)])
        let text = known >= end ? heard(in: piece).map(\.text).joined(separator: " ") : ""
        let same = piece.lowerBound == 0 && whole?.end == piece.upperBound ? whole?.reading : nil
        reading = Task { [source, turn] in
            do { try await turn?.wait() } catch { return }
            let known = await same?.value
            var answer = known?.voice == nil ? known?.text : nil
            var mixed: [Float]?
            if answer == nil {
                mixed = await cleaned(piece)
                guard !Task.isCancelled else { return }
                answer = await source.reading(ofPiece: mixed ?? samples, knowing: text)
            }
            lock.withLock {
                reading = nil
                guard !Task.isCancelled else { return }
                keep(answer, of: piece, isFromMix: mixed != nil && answer != nil)
                next()
            }
        }
    }

    private func heard(in piece: Range<Int>) -> [ASRResult.Word] {
        words.filter { piece.contains(Int(($0.start + $0.end) * 8_000)) }
    }

    private func keep(_ reading: String?, of piece: Range<Int>, isFromMix: Bool) {
        open = Piece(end: piece.upperBound, text: reading, ending: .open, isFromMix: isFromMix)
        guard let text = reading, known >= piece.upperBound,
              let parted = LeadingEnglish.parted(text, of: heard(in: piece)) else { return }
        start = Int(parted.at * 16_000)
        written.append(Piece(end: start, text: parted.sentences, ending: .sentence, isFromMix: isFromMix))
        open = Piece(end: piece.upperBound, text: parted.rest, ending: .open, isFromMix: isFromMix)
    }
}

extension LeadingEnglishSource {
    static func place(of time: Range<TimeInterval>, in count: Int) -> Range<Int> {
        let from = min(max(0, Int((time.lowerBound * 16_000).rounded())), count)
        return from..<max(from, min(Int((time.upperBound * 16_000).rounded()), count))
    }
}

/// Pure decision for whether the ordinary English single-word check may run
/// after the whole-take English writer (`EnglishWriting`) finishes or stops.
///
/// Four cases:
/// 1. `neverAsked`: writer never read the take -> check single words.
/// 2. `askedSilent(inTime:isLocked:)`: late (`!inTime`) or under Voice Lock
///    (`isLocked`, where locked conditioning may have failed over a stranger)
///    keeps the first text; unlocked in-time `nil` runs single-word check in
///    the remaining budget so owner corrections survive.
/// 3. `askedDisagreed`: writer returned text refused by `LeadingEnglish`
///    (on 90 refused practice takes, checking mended 6 words and broke 10) ->
///    keep first text.
/// 4. `askedAgreed`: writer's clean text already stood -> no check needed.
public enum EnglishWriterFallback: Sendable, Equatable {
    case neverAsked
    case askedSilent(inTime: Bool, isLocked: Bool)
    case askedDisagreed
    case askedAgreed

    /// Whether the first recognizer's text stands without running the ordinary
    /// single-word check, and (when standing) whether the writer answered in time.
    public var firstStandsInTime: Bool? {
        switch self {
        case .neverAsked: nil
        case let .askedSilent(inTime, isLocked): (!inTime || isLocked) ? false : nil
        case .askedDisagreed: true
        case .askedAgreed: true
        }
    }
}

/// The second recognizer at work on an English take. It can begin as soon as the
/// first one's words are there, beside whatever the first one still reads, and
/// whoever waits for that reading looks at `isAccepted` to give it up.
///
/// It reads the half cleaned take (`HalfCleaned`) where there is one. Whether its
/// text stands is up to `LeadingEnglish` alone, which holds it against the first
/// one's words of the take as it was recorded, or, where the lips have read it,
/// against theirs. Nobody asks who speaks: with Voice Lock those words are the
/// owner's, and without it a stranger's words are in today's text, too.
final class EnglishWriting: @unchecked Sendable {
    /// A take of at most so many seconds is read whole when it is over, whatever was
    /// read of it before: words get lost where two readings meet, and up to here the
    /// whole one is there in time. Where it isn't, what was read before counts.
    static let readsWhole: TimeInterval = 20

    /// What it wrote, and what that was held against.
    struct Written: Sendable {
        /// Nothing where only somebody else spoke (`TaughtEnglish`).
        let writer: LeadingEnglish?
        let words: [ASRResult.Word]
        let isFromMix: Bool
        var isDraft = false
    }

    private let source: SecondEarSource
    private let samples: [Float]
    private let early: EarlyEnglish?
    private let cleaner: (any VoiceCleanerTakeRunning)?
    private let expectsEnglish: Bool
    private let mix: @Sendable () async -> [Float]?

    private let lock = NSLock()
    /// What the first one has heard, and whether that is its last word.
    private var first: ASRResult?
    private var isSettled = false
    private var last: ASRResult?
    private var isFromLips = false
    /// As far as it has come with these words.
    private typealias Draft = (writer: LeadingEnglish, isFromMix: Bool)
    private var draft: Draft?
    private var work: Task<Void, Never>?
    private var hasRead = false
    /// Whether anybody was asked to read for these words, and has read anything.
    private var (isAsked, hasText) = (false, false)
    /// It listened for the person in the whole take, and only others spoke.
    private var suppressed: Written?
    /// Whatever was read once, by its place in the take.
    private var readings: [Range<Int>: Task<LeadingEnglishSource.Reading, Never>] = [:]
    /// Where the pause ends that such a reading was made in, and where the quiet begins.
    private var pause: (end: Int, spoken: Int)?
    /// Which of them end with a pause and not with the take, and whether that is still
    /// all of it for the first one's words.
    private var pauses: [Range<Int>: @Sendable (_ words: [ASRResult.Word]) -> Bool] = [:]
    /// What a piece says for everybody, while it is being read once more for the person.
    private var free: [Range<Int>: LeadingEnglishSource.Reading] = [:]
    private var sound: Task<(samples: [Float], isMix: Bool), Never>?
    private var ahead: Task<Void, Never>?
    /// Single-flight whole-take voice scan shared with `source.scope.whisperVoice`.
    private var voiceTask: Task<LeadingEarSource.Voice?, Never>?
    /// True once `ahead` began encoding recorded audio specifically for `WhisperMode`.
    private var aheadIsWhisper = false
    /// Once that listens: whether for the person, as far as a part of the take has said.
    private var listensFor: Bool??
    /// True when locked `WhisperMode` deferred non-whisper decoding so `whisperLead`
    /// owns the take without competing decodes on `CohereSecondEar`.
    private var deferredForWhisper = false
    private var ignoreWhisperDefer = false
    private var isOver = false
    private var accepted: Written?
    /// Lock rows learned from `leading.voice` on the recorded take, for fallback stranger filtering.
    private var voiceLock: [Float] = []

    /// Lock rows observed for this take, if any.
    var knownLock: [Float] { lock.withLock { voiceLock } }

    /// - Parameters:
    ///   - samples: the take as it was recorded, at 16 kHz.
    ///   - early: what is written of it already.
    ///   - cleaner: checks the owner of both live and finished mixes.
    ///   - mix: the half cleaned take, as long as `samples`, or nothing.
    init(
        _ source: SecondEarSource, samples: [Float], early: EarlyEnglish?,
        cleaner: (any VoiceCleanerTakeRunning)? = nil,
        mix: @escaping @Sendable () async -> [Float]? = { nil }
    ) {
        (self.source, self.samples, self.mix) = (source, samples, mix)
        self.cleaner = cleaner
        // Keep the prediction even when a new microphone mix invalidates live audio.
        expectsEnglish = early?.expectsEnglish ?? true
        self.early = early.flatMap { $0.matches(samples) ? $0 : nil }
        if self.early == nil { early?.cancel() }
    }

    /// Nobody knows the take's words yet. Where it will be read in one piece, that
    /// piece can be looked at: a short one always, a longer one where nothing of it
    /// was read while the person spoke.
    func hearAhead() {
        lock.withLock {
            let seconds = Double(samples.count) / 16_000
            guard !isOver, first == nil, ahead == nil, expectsEnglish,
                  let leading = source.leadingEnglish,
                  seconds <= Self.readsWhole || seconds <= LeadingEnglish.longest && early?.hasBegun != true
            else { return }
            let voice = recordedVoice()
            let sound = mixed()
            ahead = Task { [weak self, early, samples, leading] in
                let resolved = await voice?.value
                guard !Task.isCancelled else { return }
                let isWhisper = resolved.map {
                    WhisperMode.assess(hasWhisperedMark: true, steps: $0.whisperSteps).isActive
                } == true
                if isWhisper, samples.count <= DictationController.longestWhisper {
                    // Whispers always read recorded audio, never the cleaner mix.
                    guard early?.lookedAhead(of: samples)?.count != samples.count else { return }
                    let precomputed: LeadingEarSource.Voice? = leading.followsVoices ? resolved : nil
                    await leading.hearAhead(
                        samples, recorded: samples, forHim: nil,
                        knownVoice: .some(precomputed), isRecorded: true, isWhispered: true
                    ) { [weak self] in
                        self?.lock.withLock {
                            self?.aheadIsWhisper = true
                            self?.listensFor = .some(nil)
                        }
                    }
                    return
                }
                let sound = await sound.value
                guard !Task.isCancelled, sound.isMix || early?.lookedAhead(of: samples) == nil else { return }
                let forHim = sound.isMix ? early?.prefersHim() : nil
                // The first one's words say it in a moment.
                guard !sound.isMix || forHim != nil || (early?.asked ?? 0) == 0 else { return }
                let precomputed: LeadingEarSource.Voice? = leading.followsVoices ? resolved : nil
                await leading.hearAhead(
                    sound.samples, recorded: samples, forHim: forHim,
                    knownVoice: .some(precomputed), isRecorded: !sound.isMix
                ) { [weak self] in
                    self?.lock.withLock { self?.listensFor = .some(forHim) }
                }
            }
        }
    }

    /// The first one has heard the recorded take. Only the first call counts.
    /// - Parameter isFinal: false where it listens once more. The reading begins
    ///   at once, but its text only counts against the words of `settle`.
    func begin(_ first: ASRResult, isFinal: Bool = true) {
        lock.withLock {
            guard !isOver, self.first == nil else { return }
            isSettled = isFinal || last != nil
            write(against: isFinal && !isFromLips ? first : last ?? first)
        }
    }

    /// What the first one has heard at last, which may be known before anybody
    /// begins. Nothing is read twice for it.
    /// - Parameter isFromLips: what the mouth was seen saying counts instead of
    ///   anything heard before, also of words that were final.
    func settle(_ last: ASRResult, isFromLips: Bool = false) {
        lock.withLock {
            guard !isOver else { return }
            if isSettled, !isFromLips {
                guard early != nil, self.last == nil else { return }
                self.last = last
                checkPause()
                return
            }
            let wasDeferred = deferredForWhisper
            (self.last, self.isFromLips) = (last, isFromLips)
            guard let first else { return }
            (isSettled, accepted) = (true, nil)
            guard first.words != last.words || first.usedSpeakerConditioning != last.usedSpeakerConditioning
                || (wasDeferred && isFromLips) else {
                if hasRead { accepted = settled() }
                return
            }
            write(against: last)
        }
    }

    /// Whether its text stands, so that nobody needs another reading.
    var isAccepted: Bool { valid(lock.withLock { accepted }) != nil }

    var isCancelled: Bool { lock.withLock { isOver } }

    var hasActiveWork: Bool { lock.withLock { !isOver && (work != nil || accepted != nil) } }

    /// Resumes normal decoding if `write(against:)` deferred for `WhisperMode`
    /// but the caller proceeded to `leadEnglish` (e.g. `take.cleaning != nil`).
    func ensureNotDeferred() {
        lock.withLock {
            guard !isOver else { return }
            ignoreWhisperDefer = true
            guard deferredForWhisper, let current = last ?? first else { return }
            write(against: current)
        }
    }

    /// A cached answer can outlive the voice it was made with. This includes
    /// the decision that nobody but a stranger spoke.
    private func valid(_ answer: Written?) -> Written? {
        if answer?.isFromMix == true, cleaner?.isOwnerValid == false { return nil }
        return answer
    }

    /// Four-case fallback decision when `leadEnglish` did not accept the writer's text.
    func fallback(isLocked: Bool) -> EnglishWriterFallback {
        lock.withLock {
            guard isAsked else { return .neverAsked }
            guard hasRead else { return .askedSilent(inTime: false, isLocked: isLocked) }
            return hasText ? .askedDisagreed : .askedSilent(inTime: true, isLocked: isLocked)
        }
    }

    /// The same, once it has read the take.
    func isWritten() async -> Bool {
        while let work = lock.withLock({ work }) {
            await work.value
            if lock.withLock({ self.work == work }) { break }
        }
        return isAccepted
    }

    /// Its text, or nothing where that isn't the take. It waits until `end` and no
    /// longer: what isn't read by then the first one has written.
    func finish(by end: ContinuousClock.Instant, checkingSpelling: Bool = false) async -> Written? {
        let clock: any LipDeadlineClock = source.scope?.clock ?? ContinuousClock()
        let left = clock.now.duration(to: end)
        if left > .zero {
            // Leave time to check a draft only where the Lock is still reading it. Without
            // a tolerance macOS wakes up to a tenth of the wait later, and all of it is gone.
            let reserve = min(.milliseconds(25), left / 4)
            let shared = source.scope?.end.map { $0 <= end + reserve } ?? false
            let check = source.leadingEnglish?.voice != nil && (checkingSpelling || shared)
            _ = try? await withTranscriptionDeadline(left, sleep: { [self] in
                if check {
                    // The draft can still land while the last moments run.
                    for left in stride(from: 5, through: 0, by: -1) {
                        try await clock.sleep(until: end - reserve * left / 5, tolerance: .zero)
                        if lock.withLock({
                            !hasRead && !free.isEmpty && draft?.writer.isUntouched == true && settled() != nil
                        }) { return }
                    }
                }
                try await clock.sleep(until: end, tolerance: .zero)
            }) { await self.isWritten() }
        }
        return valid(lock.withLock {
            defer { stop() }
            guard !isOver, !Task.isCancelled else { return nil }
            return accepted ?? settled()
        })
    }

    /// - Parameter looksOn: what is heard ahead goes on, for whoever reads the take in another way.
    func cancel(looksOn: Bool = false) {
        lock.withLock {
            accepted = nil
            stop(looksOn: looksOn)
        }
    }

    /// The sound it reads, for whoever reads it with the camera.
    func sound() async -> [Float] { await lock.withLock { mixed() }.value.samples }

    // MARK: - With the lock held

    private func stop(looksOn: Bool = false) {
        isOver = true
        work?.cancel()
        sound?.cancel()
        if !looksOn {
            ahead?.cancel()
            voiceTask?.cancel()
        }
        readings.values.forEach { $0.cancel() }
    }

    /// A final reading can still be short of a word heard after its pause.
    private func checkPause() {
        guard let pause, pause.end < samples.count, let last, let word = last.words.last,
              word.end * 16_000 > Double(pause.end), !EarlyEnglish.isOver(word, by: pause.spoken),
              let first, EarlyEnglish.endsAnew(last.words.map(\.text), since: first.words.map(\.text)) else { return }
        accepted = nil
        // The reading we cancel can be this very task.
        guard source.scope?.remaining() != .zero else { return stop() }
        readings.removeValue(forKey: samples.indices)?.cancel()
        (self.pause, pauses[samples.indices], free[samples.indices]) = (nil, nil, nil)
        write(against: last)
    }

    private func write(against first: ASRResult) {
        (self.first, draft, work, hasRead, suppressed, deferredForWhisper) = (first, nil, nil, false, nil, false)
        (isAsked, hasText) = (false, false)
        guard let leading = source.leadingEnglish, !first.words.isEmpty,
              source.language(of: first.text) == .english else {
            let keepWhisperAhead = first.usedSpeakerConditioning
                && source.whisperVoice != nil
                && samples.count <= DictationController.longestWhisper
                && !SecondEar.hasRussianLetter(first.text)
            if !keepWhisperAhead { ahead?.cancel() }
            early?.cancel()
            return
        }
        let checkWhisper = first.usedSpeakerConditioning
            && source.whisperVoice != nil
            && samples.count <= DictationController.longestWhisper
            && !isFromLips
            && !ignoreWhisperDefer
        let voice = checkWhisper ? recordedVoice() : nil
        work = Task.detached(priority: .userInitiated) { [self] in
            if let voice {
                let resolved = await voice.value
                guard !Task.isCancelled else { return }
                if let resolved,
                   WhisperMode.assess(hasWhisperedMark: true, steps: resolved.whisperSteps).isActive {
                    let shouldDefer = lock.withLock { () -> Bool in
                        guard !isOver, self.first == first, !ignoreWhisperDefer else { return false }
                        deferredForWhisper = true
                        return true
                    }
                    if shouldDefer { return }
                }
            }
            await write(first, by: leading)
            lock.withLock {
                guard !isOver, self.first == first, source.scope?.remaining() != .zero else { return }
                hasRead = true
                accepted = settled()
            }
        }
    }

    private func recordedVoice() -> Task<LeadingEarSource.Voice?, Never>? {
        if let voiceTask { return voiceTask }
        let whisperListener = source.whisperVoice
        let englishListener = source.leadingEnglish?.voice
        guard let primary = whisperListener ?? englishListener else { return nil }
        let scope = source.scope
        let limit = source.limit(min(samples.count, SecondEarSource.longestTake))
        let samples = self.samples
        let task = Task<LeadingEarSource.Voice?, Never> {
            let first: LeadingEarSource.Voice?
            if let scope {
                first = await scope.whisperVoice(
                    samples: samples, ranges: [samples.indices], limit: limit, by: primary
                )
            } else {
                first = await primary(samples)
            }
            guard !Task.isCancelled else { return nil }
            if let first {
                if whisperListener == nil || englishListener == nil
                    || WhisperMode.assess(hasWhisperedMark: true, steps: first.whisperSteps).isActive
                    || (!first.mark.isEmpty && first.lock.count >= 4) {
                    return first
                }
            }
            if whisperListener != nil, let englishListener {
                return await englishListener(samples)
            }
            return first
        }
        voiceTask = task
        return task
    }

    /// The text as it stands.
    private func settled() -> Written? {
        // Where the piece that was begun before the key came up still isn't there,
        // what was written before it counts.
        guard isSettled, work != nil, let first else { return nil }
        if let suppressed { return suppressed }
        let read = draft.flatMap { $0.writer.isUntouched ? forEverybody($0) : $0 }
        guard let result = read ?? early.map({ begun(first, with: $0.pieces, isLast: true) }) else { return nil }
        var writer = result.writer
        while writer.piece() != nil { writer.take(nil) }
        guard let outcome = writer.outcome(), source.language(of: outcome.text) == .english else { return nil }
        return Written(writer: writer, words: first.words, isFromMix: result.isFromMix,
                       isDraft: read != nil && draft?.writer.isUntouched == true)
    }

    /// The take without the person's own reading, which isn't there in time.
    private func forEverybody(_ draft: Draft) -> Draft? {
        var (writer, isFromMix) = draft
        guard let piece = writer.piece(),
              let free = free[LeadingEnglishSource.place(of: piece.time, in: samples.count)] else { return nil }
        writer.take(free.text, isLocked: first?.usedSpeakerConditioning == true)
        isFromMix = isFromMix || free.isFromMix
        return writer.isUntouched ? nil : (writer, isFromMix)
    }

    /// - Parameter isAll: whether every word of a short take is in it. Then all of the
    ///   take is read where others are heard, also what is far from the words: that
    ///   was looked at already, and the person has to be told from them in all of it.
    private func reading(
        _ piece: Range<Int>, of first: String, firstWords: [ASRResult.Word], isAll: Bool, by leading: LeadingEnglishSource
    ) -> Task<LeadingEnglishSource.Reading, Never> {
        if let reading = readings[piece] {
            guard let isStill = pauses[piece], !isStill(self.first?.words ?? []) else { return reading }
            // The first one has heard a word behind the pause since.
            reading.cancel()
            (pauses[piece], free[piece]) = (nil, nil)
        }
        let sound = mixed()
        let voice = recordedVoice()
        let forHim = self.first.flatMap { early?.prefersHim(knowing: $0.words) }
        let reading = Task<LeadingEnglishSource.Reading, Never> { [early, samples, ahead] in
            let sound = await sound.value
            guard !Task.isCancelled else { return .init(text: nil) }
            let readsAll = isAll && (sound.isMix || leading.trustsAim)
            let isWhole = piece == samples.indices || readsAll
            // Whoever listens to this very sound for the same person already is half
            // through: the reading goes on from there. Any other look only costs time.
            if !isWhole || lock.withLock({ aheadIsWhisper || listensFor != .some(sound.isMix ? forHim : nil) }) {
                ahead?.cancel()
            }
            let meanwhile = { [self] (reading: LeadingEnglishSource.Reading) in
                lock.withLock { if !Task.isCancelled { free[piece] = .init(text: reading.text, isFromMix: sound.isMix) } }
            }
            let piece = readsAll ? samples.indices : piece
            if !sound.isMix, piece == sound.samples.indices, let early {
                let words = ending(piece) { early.isStillWhole($0) }
                let first = words.map(\.text).joined(separator: " ")
                if let last = words.last, let known = await early.whole(
                    of: samples, saying: first, firstWords: words, last: last, usingPause: usingPause, meanwhile: meanwhile
                ) {
                    ahead?.cancel()
                    return known
                }
                guard !Task.isCancelled else { return .init(text: nil) }
                // The paused reading cannot supply the final text, but the samples
                // it looked at can still be used.
                if let last = words.last, let quiet = early.quietBegins,
                   let known = early.lookedAhead(of: samples, last: last) {
                    ahead?.cancel()
                    early.cancel(looksOn: true)
                    _ = ending(piece) { $0.last.map { EarlyEnglish.isOver($0, by: quiet) } ?? false }
                    usingPause(end: known.count, spoken: quiet)
                    guard !Task.isCancelled else { return .init(text: nil) }
                    let precomputed: LeadingEarSource.Voice??
                    if leading.followsVoices, known.count == samples.count {
                        precomputed = .some(await voice?.value)
                        guard !Task.isCancelled else { return .init(text: nil) }
                    } else {
                        precomputed = nil
                    }
                    return await leading.reading(
                        of: known, recorded: known, knowing: first, firstWords: words,
                        takeCount: samples.count, knownVoice: precomputed, isRecorded: true, meanwhile: meanwhile
                    )
                }
                _ = ending(piece, nil)
            }
            early?.cancel()
            guard !Task.isCancelled else { return .init(text: nil) }
            guard piece == samples.indices else {
                let text = await leading.reading(ofPiece: Array(sound.samples[piece]), knowing: first)
                return .init(text: text, isFromMix: sound.isMix)
            }
            // The parts were read half cleaned, and say nothing about the recorded take.
            let precomputed: LeadingEarSource.Voice?? = leading.followsVoices ? .some(await voice?.value) : nil
            guard !Task.isCancelled else { return .init(text: nil) }
            var answer = await leading.reading(
                of: sound.samples, recorded: samples, knowing: first, firstWords: firstWords,
                forHim: sound.isMix ? forHim : nil, knownVoice: precomputed, isRecorded: !sound.isMix,
                meanwhile: meanwhile
            )
            answer.isFromMix = sound.isMix
            return answer
        }
        readings[piece] = reading
        return reading
    }

    /// The final words can arrive before the pause is chosen.
    private func usingPause(end: Int, spoken: Int) {
        lock.withLock {
            guard !Task.isCancelled else { return }
            pause = (end, spoken)
            checkPause()
        }
    }

    /// Notes what a reading ends with, and gives the first one's words of this moment:
    /// it may have listened again since the reading was asked for.
    private func ending(
        _ piece: Range<Int>, _ isStill: (@Sendable (_ words: [ASRResult.Word]) -> Bool)?
    ) -> [ASRResult.Word] {
        lock.withLock {
            if !Task.isCancelled { pauses[piece] = isStill; pause = nil }
            return first?.words ?? []
        }
    }

    /// The sound it reads: the half cleaned take, which is there soon after the key
    /// or not at all, or the recorded one.
    private func mixed() -> Task<(samples: [Float], isMix: Bool), Never> {
        if let sound { return sound }
        if cleaner?.isKnownNotToClean == true {
            let task = Task<(samples: [Float], isMix: Bool), Never> { (samples, false) }
            sound = task
            return task
        }
        let patience = (source.leadingEnglish?.patience ?? .zero) * 0.7
        let task = Task { [mix, samples] () -> (samples: [Float], isMix: Bool) in
            let mix = try? await withTranscriptionDeadline(patience, operation: mix)
            return mix?.count == samples.count ? (mix!, true) : (samples, false)
        }
        sound = task
        return task
    }

    // MARK: - Without it

    private func write(_ first: ASRResult, by leading: LeadingEnglishSource) async {
        let isShort = Double(samples.count) / 16_000 <= Self.readsWhole
        if !isShort, early?.hasBegun == true { note(first) }
        let pieces = isShort ? [] : await early?.finish() ?? []
        if pieces.contains(where: { $0.text != nil }) { note(first, hasText: true) }
        var draft = begun(first, with: pieces)
        while keep(draft, of: first), let piece = draft.writer.piece() {
            let pieceWords = Array(first.words[piece.words])
            let text = pieceWords.map(\.text).joined(separator: " ")
            let place = LeadingEnglishSource.place(of: piece.time, in: samples.count)
            let reading = lock.withLock {
                isOver ? nil : self.reading(
                    place, of: text, firstWords: pieceWords, isAll: isShort && piece.words == first.words.indices, by: leading
                )
            }
            if reading != nil { note(first) }
            let read = await reading?.value
            if let readLock = read?.lock, readLock.count >= 4 {
                lock.withLock { if !isOver { voiceLock = readLock } }
            }
            if read?.text != nil { note(first, hasText: true) }
            if read?.isFromMix == true, read?.text != nil { draft.isFromMix = true }
            let isTaught = first.usedSpeakerConditioning && read?.voice != nil
            // Asked of a whole take only: in the middle of one the first one's words stand.
            if isTaught, piece.words == first.words.indices, let text = read?.text, let voice = read?.voice,
               TaughtEnglish.isSomebodyElses(text, voice) {
                return leaveOut(first, isFromMix: draft.isFromMix)
            }
            draft.writer.take(read?.text, isLocked: first.usedSpeakerConditioning, isTaught: isTaught,
                              isAimed: leading.trustsAim, lock: read?.lock ?? [])
        }
    }

    private func note(_ first: ASRResult, hasText: Bool = false) {
        lock.withLock {
            guard !isOver, self.first == first else { return }
            (isAsked, self.hasText) = (true, self.hasText || hasText)
        }
    }

    private func leaveOut(_ first: ASRResult, isFromMix: Bool) {
        lock.withLock {
            if !isOver, self.first == first { suppressed = Written(writer: nil, words: first.words, isFromMix: isFromMix) }
        }
    }

    /// The take with what was written of it while the person spoke.
    /// - Parameter isLast: whether nothing more of it is read.
    private func begun(_ first: ASRResult, with pieces: [EarlyEnglish.Piece], isLast: Bool = false) -> Draft {
        let isLocked = first.usedSpeakerConditioning
        var writer = LeadingEnglish(first: first.words, length: Double(samples.count) / 16_000)
        var isFromMix = false
        for piece in pieces where writer.piece(until: Double(piece.end) / 16_000) != nil {
            guard piece.ending == .open else {
                isFromMix = isFromMix || piece.isFromMix
                writer.take(piece.text, isLocked: isLocked, ending: piece.ending)
                continue
            }
            // It is read again with the rest, all of it or from its last sentence on,
            // where that isn't too much.
            guard isLast || writer.rest > Self.longestRest else { continue }
            isFromMix = isFromMix || piece.isFromMix
            var again = writer
            again.take(piece.text, isLocked: isLocked, ending: .open)
            writer.take(piece.text, isLocked: isLocked, ending: .cut)
            if !isLast, writer.rest > 0, again.rest <= Self.longestRest { writer = again }
        }
        return (writer, isFromMix)
    }

    /// Nobody needs the rest where the take is over or the first one has other words.
    private func keep(_ draft: Draft, of first: ASRResult) -> Bool {
        lock.withLock {
            guard !isOver, self.first == first else { return false }
            self.draft = draft
            return true
        }
    }

    /// The most of a take, in seconds, that is read a second time for the sake of
    /// a whole sentence.
    private static let longestRest = 12.0
}

extension DictationController {
    /// An English take as the second recognizer writes it (`EnglishWriting`), or
    /// nothing where today's way is the better one: a person who wants every word,
    /// another language, no answer in time, a text that isn't the person's, or one
    /// that would not do what the person asked for ("new line", "scratch that").
    static func leadEnglish(
        _ take: SecondHearing, by writing: EnglishWriting, until end: ContinuousClock.Instant,
        answering: ContinuousClock.Instant? = nil
    ) async -> SecondHearing.Outcome? {
        let source = take.source, asked = ContinuousClock.now, door = SecondReadingDoor(take.refused)
        defer { writing.cancel() }
        // Untimed English text cannot tell which words came from a refused stretch.
        guard door.allowsAll(of: take.samples.indices) else { return nil }
        async let todays: TextPipeline.Run = {
            if let existing = take.original.get() { return existing }
            let original = await processed(take)
            take.original.set(original)
            return original
        }()
        // What it has written by `answering` counts; its spelling has until `end`.
        writing.ensureNotDeferred()
        guard let answer = await writing.finish(by: min(end, answering ?? end), checkingSpelling: take.scorer != nil)
        else { return nil }
        func report(_ reason: LeadingEar.Reason) -> SecondEarReport {
            SecondEarReport(
                language: .english, audio: take.length, waited: asked.duration(to: .now), answered: true, changes: 0,
                led: reason
            )
        }
        let original = await todays
        let beforeMix = answer.isFromMix ? original : nil
        guard let writer = answer.writer else {
            // Nobody overrules what the mouth was seen saying.
            guard take.cleaning?.lips == nil else { return nil }
            return .init(run: original, report: report(.stranger), isSomebodyElse: true, beforeMix: beforeMix)
        }

        // The first one may have gone on listening meanwhile, and `take` have
        // another text than the one this was held against.
        var (text, words, first) = (take.text, take.words, original)
        if answer.words.map(\.text) != words.map(\.text) {
            words = answer.words
            text = ParagraphBreaks.mark(words.map(\.text).joined(separator: " "), words: words)
            first = await processed(text, words: words, by: take.pipeline, scorer: nil, displaced: true)
        }
        guard let keeping = source.keeping(in: text, words: words, afterDictionary: first.provenance.afterDictionary),
              let outcome = writer.outcome(keeping: keeping),
              door.admit(untimed: outcome.text, heard: take.samples.indices) != nil,
              source.language(of: outcome.text) == .english else { return nil }

        func written(_ text: String, _ words: [ASRResult.Word]) async -> TextPipeline.Run {
            await processed(
                text, words: words, by: take.pipeline, scorer: words.isEmpty ? nil : take.scorer,
                displaced: !words.isEmpty && take.displaced
            )
        }
        // The same two in one paragraph each: only spoken line breaks count.
        func unbroken(_ text: String, _ run: TextPipeline.Run) async -> TextPipeline.Run {
            guard text.contains(ParagraphBreaks.marker) else { return run }
            return await written(text.replacing(String(ParagraphBreaks.marker), with: " "), [])
        }
        let run: TextPipeline.Run
        if let scorer = take.scorer, !outcome.words.isEmpty {
            // Asking the engine about a name is part of the same optional read.
            let scope = source.scope ?? TakeScope(end: end)
            // If spelling the draft stalls, return the scored original before the shared cutoff.
            let left = scope.clock.now.duration(to: end)
            let budget = answer.isDraft && scope.end == end ? left * 0.75 : left
            guard let checked = await scope.inTime(upTo: budget, {
                runPipeline(
                    outcome.text, words: outcome.words, by: take.pipeline, scorer: scorer, displaced: take.displaced
                )
            }) else { return .init(run: original) }
            run = checked
        } else {
            run = await written(outcome.text, outcome.words)
        }
        let flat = (second: await unbroken(outcome.text, run), first: await unbroken(text, first))
        guard SecondEarSource.mayLead(run, insteadOf: first, of: text, unbroken: flat) else { return nil }
        return .init(run: run, written: (outcome.text, outcome.words), report: report(outcome.reason), beforeMix: beforeMix)
    }

    /// The second one at work on an English take. Where nobody has begun it yet, not
    /// on a cleaned text: the first one's words of the recorded take are gone by then.
    static func writing(of take: SecondHearing) -> EnglishWriting? {
        guard take.source.leadingEnglish != nil, !take.pipeline.isWordForWord,
              take.refused.allowsUntimed(take.samples.indices) else { return nil }
        if let writing = take.writing {
            guard !writing.isCancelled, writing.hasActiveWork || take.source.language(of: take.text) == .english else {
                return nil
            }
            return writing
        }
        guard take.cleaning?.isUsed != true, take.source.language(of: take.text) == .english,
              take.source.hasTime(for: take.samples.count, early: take.early?.english) else { return nil }
        let writing = EnglishWriting(take.source, samples: take.samples, early: take.early?.english)
        writing.begin(ASRResult(
            text: take.text, words: take.words, audioDuration: Double(take.samples.count) / 16_000,
            processingDuration: 0, usedSpeakerConditioning: take.isLocked
        ))
        return writing
    }
}

extension SecondEarSource {
    /// Whether a reading that begins now can still count. What was read in a pause can
    /// anyway, and a long take in pieces has its own time.
    func hasTime(for samples: Int, early: EarlyEnglish?) -> Bool {
        samples > Self.longestTake || early?.hasAnswer == true || limit(samples) > .zero
    }

    /// Which of the first recognizer's words the second one may not write its own
    /// way: what the dictionary or the person's own words made of them. Nothing at
    /// all where `text` is not these words.
    func keeping(in text: String, words: [ASRResult.Word], afterDictionary: String) -> Set<Int>? {
        guard text.split(whereSeparator: \.isWhitespace).map(String.init)
            == words.map(\.text).filter({ !$0.isEmpty }) else { return nil }
        let kept = SecondEar.keeping(in: text, afterDictionary: afterDictionary, taught: taught)
        guard !kept.isEmpty else { return [] }
        var places = Set<Int>()
        var next = 0
        for (index, word) in words.enumerated() {
            let count = SecondEar.plainWords(in: word.text).count
            if (next..<next + count).contains(where: kept.contains) { places.insert(index) }
            next += count
        }
        return places
    }
}
