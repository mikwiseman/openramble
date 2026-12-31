import Foundation

/// What became of a whisper that the small network aimed (`TwoReaders`).
enum TwiceRead: Sendable, Equatable {
    /// Not such a take, or something failed: everything goes on as without the rule.
    case notAsked
    /// The first recognizer's words stand.
    case first
    /// `byMouth`: the camera saw the person say it, so nobody has to ask whose whisper it is.
    /// `lips` is there where they were read, and nobody writes by it: it is only counted.
    case text(String, waited: Duration, byMouth: Bool = false, lips: LipsSaid? = nil)
    /// The network heard nobody speak to this Mac.
    case nobody
    /// Neither Voice Lock nor the reading that follows the person's voice heard any of their
    /// words beside somebody else. Nothing is written, and nobody looks for words again:
    /// they could only be the other one's.
    case blank

    /// The same without the words, for the journal.
    var route: WhisperNumbers.Route {
        switch self {
        case .notAsked: .notAsked
        case .first: .first
        case .text: .second
        case .nobody: .nobody
        case .blank: .blank
        }
    }

    /// What is written then. Nil while the ways back from silence are still open.
    func words(orFirst first: String) -> String? {
        switch self {
        case let .text(text, _, _, _): text
        case .first: first
        case .nobody, .blank: ""
        case .notAsked: nil
        }
    }
}

extension DictationController {
    /// Whether a long take, aimed piece by piece, holds nobody who spoke to this Mac. What a
    /// take aimed as a whole is asked in `readTwice`, where the same readers are there.
    nonisolated static func isNobodys(
        _ recording: CapturedRecording, recognized: ASRResult, by source: SecondEarSource?, expectsEnglish: Bool
    ) -> Bool {
        guard let source, source.sureEnglish != nil, let samples = recording.samples, recognized.usedSpeakerConditioning,
              TwoReaders.isUnclear(recognized.text) ? expectsEnglish : source.language(of: recognized.text) == .english
        else { return false }
        return AimSigns.isNobody(recording.pieceSigns, of: samples.count, firstWords: TwoReaders.wordCount(recognized.text))
    }

    /// Whether a take of somebody whose voice Ramble doesn't know holds only others. The words
    /// then stay out: without the voice nobody but the small network says so.
    nonisolated static func isSurelyNobodys(_ recording: CapturedRecording) -> Bool {
        if let signs = recording.aimSigns { return signs.isSurelyNobody }
        return recording.samples.map { AimSigns.isSurelyNobody(recording.pieceSigns, of: $0.count) } ?? false
    }

    /// Reads an English whisper the second time and decides between the two readings.
    ///
    /// A take spoken aloud goes on as ever: the second one has its own rule there.
    /// Beside others it reads once more and follows the person's voice (`followingEnglish`).
    /// `look` is what the camera saw of a whisper; the lips are read beside the second one.
    /// `isProven`: the voice alone has shown that it is the person's whisper.
    /// `isUntaught`: Ramble doesn't know the person's voice. The microphones were aimed at them
    /// all the same, so the second one reads their whisper there, and nobody asks whose it is.
    /// Beside others it follows the voice of their last whisper (`LastWhisper`).
    ///
    /// Without `expectsEnglish` the last dictation was in another language. A whisper of which
    /// the first one heard next to nothing is read all the same, but only what the second one
    /// is sure of counts. Until then everything stays as it is for the ways back from silence.
    nonisolated static func readTwice(
        _ signs: AimSigns, recognized: ASRResult, samples: [Float], by source: SecondEarSource,
        mayRead: Bool = true, expectsEnglish: Bool, scope: TakeScope, look: LipLook? = nil, isProven: Bool = true,
        isUntaught: Bool = false, begins: @Sendable () -> Void
    ) async -> TwiceRead {
        // Three dots are no word.
        let firstWords = TwoReaders.wordCount(recognized.text)
        let isEnglish = source.language(of: recognized.text) == .english
        guard let sure = source.sureEnglish, samples.count <= SecondEarSource.longestTake else { return .notAsked }
        // Nobody noticed a whisper. The person may have spoken all the same.
        let mayBeLost = mayRead && !isUntaught && SeenSpeaking.isPossible(signs, firstWords: firstWords)
            && look?.mouth.isThePersons() == true
        guard signs.isWhisper || mayBeLost || !isUntaught && signs.isNobody(firstWords: firstWords) else { return .notAsked }
        let isGuess = TwoReaders.isGuess(recognized.text, expectsEnglish: expectsEnglish)
        guard isGuess ? signs.isWhisper : isEnglish || TwoReaders.isUnclear(recognized.text) else { return .notAsked }
        let look = mayRead && (signs.isWhisper || mayBeLost) && source.lipListeners != nil
            && (!isUntaught || LipListeners.mayHelpSomebodyNew(signs, in: samples)) ? look : nil
        // Whoever has words already waits less for their lips, and not at all where they can't be in time.
        let patience = (look?.left() ?? whisperPatience) - (firstWords == 0 ? .zero : SeenSpeaking.sooner)
        if mayBeLost {
            guard let look, look.isInTime(patience), let near = await source.lipListeners?.likeness(samples).flatMap(LipListeners.middle),
                  near < SeenSpeaking.surelyTheirs else { return .notAsked }
        }
        let route = isUntaught ? .second : TwoReaders.route(signs, firstWords: firstWords)
        if route == .nobody { return isGuess ? .notAsked : .nobody }
        // Only the lips, or the second one while it follows the person's voice, can tell their
        // words from a neighbour's where the first one wrote nothing. After a gap in the sound
        // nobody reads it again, but a refusal stands.
        let unasked: TwiceRead? = switch route {
        case .blank: isGuess || mayBeLost ? .notAsked : .blank
        case .today: .notAsked
        case .nobody, .second: mayRead && (isEnglish || isUntaught && firstWords == 0) ? nil : .notAsked
        }
        var follow = mayRead && !signs.isAlone ? source.followingEnglish : nil
        if isUntaught {
            follow = nil
            if mayRead, !signs.isAlone, let whisper = source.followingAWhisper { follow = { await whisper($0, $1, signs) } }
        }
        if look == nil, let unasked, route != .blank || follow == nil { return unasked }
        if !isGuess, !mayBeLost { begins() }
        if !mayBeLost { look?.isAsked() }
        let asked = ContinuousClock.now, limit = source.limit(samples.count), limitEnds = scope.clock.now + limit
        let toChoose = LipPatience.toChoose(for: Double(samples.count) / 16_000)
        let camera = ReadyLatch<Bool>()
        let looking = look.map { look in
            Task(priority: .userInitiated) {
                let seen = await look.read()
                camera.resolve(seen != nil)
                return seen
            }
        }
        defer { looking?.cancel() }
        /// A new sentence with the person's taught words and a dialling sign as they were,
        /// or nil where it touches a taught word and the first one's words stand.
        func keeping(_ text: String) -> String? {
            if !source.taught.isEmpty {
                let kept = SecondEar.keeping(in: recognized.text, afterDictionary: recognized.text, taught: source.taught)
                if !kept.isEmpty {
                    let changes = SecondEar.steps(
                        from: SecondEar.plainWords(in: recognized.text).map(\.letters),
                        to: SecondEar.plainWords(in: text).map(\.letters)
                    )
                    for change in changes where !change.same {
                        let start = change.old.lowerBound
                        if !kept.isDisjoint(with: change.old)
                            || (change.old.isEmpty && kept.contains(start - 1) && kept.contains(start)) { return nil }
                    }
                }
            }
            return LeadingEnglish.keepingDialledSigns(
                in: text, of: recognized.words, length: Double(samples.count) / 16_000
            )
        }
        func says(_ text: String?) -> TwiceRead? {
            guard let text, EmptyTakeFallback.hasSpokenContent(text),
                  EnglishEyesRule.says(text, seconds: Double(samples.count) / 16_000),
                  let kept = keeping(text) else { return nil }
            return .text(kept, waited: asked.duration(to: .now))
        }
        /// What the two readings say on their own.
        func withoutLips(_ second: [TwoReaders.Word]) -> TwiceRead {
            unasked ?? says(TwoReaders.text(firstWords: firstWords, second: second)) ?? .first
        }
        /// What they say with the third one, which follows the person's voice. Nil where
        /// nobody needs it, or where it isn't there in time: in a whisper late is better than
        /// wrong (`whisperPatience`), but it takes as long as the second one, and where that
        /// can't be, nobody waits for nothing.
        var followed: String?
        func withTheVoice(_ second: [TwoReaders.Word]) async -> TwiceRead? {
            let english = second.map(\.text).joined(separator: " "), locked = recognized.text
            let took = asked.duration(to: .now), left = scope.remaining(upTo: max(limit, whisperPatience) - took)
            guard let follow, firstWords == 0 || LipTeam.words(locked) != LipTeam.words(english), took <= left,
                  let own = await scope.inTime(upTo: left, { await follow(english, samples) }) else { return nil }
            followed = own
            let isPossible = EnglishEyesRule.says(own, seconds: Double(samples.count) / 16_000)
            // Without a taught voice the first one wrote down whoever it heard and has no say.
            let heard = isPossible ? own : ""
            let whose = isUntaught
                ? LipTeam.heardFromSomebodyNew(free: english, following: heard)
                : LipTeam.heardBesideOthers(locked: locked, english: english, following: heard)
            // A part of a sentence that is turned down here isn't put before the lips either.
            if isUntaught, whose == .locked, EmptyTakeFallback.hasSpokenContent(heard) { followed = nil }
            let chosen = switch whose {
            case .english: says(english)
            case .following: says(own)
            case .locked, .lips: nil as TwiceRead?
            }
            return chosen ?? (isUntaught ? withoutLips(second) : unasked ?? .first)
        }
        if unasked == nil,
           let other = await anotherTongue(in: samples, of: recognized, by: source, scope: scope, until: asked + limit) {
            return keeping(other).map { .text($0, waited: asked.duration(to: .now)) } ?? .first
        }
        let hearing = Task(priority: .userInitiated) { await sure(samples) }
        defer { hearing.cancel() }
        if mayBeLost {
            guard let said = await scope.inTime(upTo: patience, { await looking?.value }) ?? nil,
                  SeenSpeaking.isLost(recognized.text, lips: said.sentence) else { return .notAsked }
        }
        var second = await scope.inTime(upTo: scope.clock.now.duration(to: limitEnds)) { await hearing.value }
        var hadTime = scope.clock.now < limitEnds
        if second == nil, !hadTime, !isGuess, let left = look?.left(), camera.currentValue != false {
            // Without its words nobody asks the lips.
            let more = LipPatience.forTheEnglishModel(ordinary: .zero, left: left, toChoose: toChoose)
            second = await scope.inTime(upTo: more) { await hearing.value }
            hadTime = second != nil
        }
        // Who had no time for it now isn't asked the same a second time.
        guard let second else {
            if mayBeLost { return .notAsked }
            if !hadTime { look?.cameTooLate() }
            if let unasked { return unasked }
            return hadTime ? .notAsked : .first
        }
        // Two or three words spoken aloud may be in another language, whatever was dictated last.
        if isGuess || mayBeLost && firstWords > 0 && !isEnglish {
            guard TwoReaders.isSureOfEnglish(second),
                  source.language(of: second.map(\.text).joined(separator: " ")) == .english else { return .notAsked }
        }
        if isGuess { begins() }
        if isUntaught, let looking, var look, let listeners = source.lipListeners {
            let voice = await withTheVoice(second) ?? withoutLips(second)
            // A few words in another language stay as they are, unless the lips say it better. Without a camera nobody
            // would have asked the second one.
            let ears = unasked ?? voice, heard = unasked == nil ? voice.words(orFirst: recognized.text) : recognized.text
            let free = second.map(\.text).joined(separator: " "), own = followed
            let seen = LipLook(mouth: look.mouth, take: look.take, read: { await looking.value })
            look.sawNobody = { camera.currentValue == false }
            let said = await look.decide(in: scope, upTo: .zero, orWhileSeen: look.left() ?? .zero) {
                await listeners.sentenceOfSomebodyNew(
                    free: free, following: own, ears: heard, look: seen,
                    othersWereLouder: signs.othersWereLouder, in: samples
                )
            }
            if said == nil, camera.currentValue == nil, look.isWanted { look.cameTooLate() }
            guard let said, let words = keeping(said.text) else { return ears }
            return .text(words, waited: asked.duration(to: .now), lips: said.lips)
        }
        if let looking, var look, let listeners = source.lipListeners {
            let isAlone = signs.isAlone, heard = ReadyLatch<LipListeners.Said>(), areAsked = ReadyLatch<Bool>()
            // Without a face it is as without a camera: beside others the reading that follows the
            // person's voice still has its time (`withTheVoice`).
            look.sawNobody = { camera.currentValue == false && (isAlone || heard.currentValue != nil) }
            let ordinary = max(.zero, limit - asked.duration(to: .now))
            let ears = LipTeam.words(recognized.text)
            let earsAgree = !ears.isEmpty && ears == LipTeam.words(second.map(\.text).joined(separator: " "))
            let wait = LipPatience.wait(
                ordinary: ordinary, left: look.left(), isAlone: isAlone, isProven: isProven, earsAgree: earsAgree
            )
            let lipsEnd = wait > ordinary ? scope.clock.now + wait - toChoose : nil
            let seen = LipLook(mouth: look.mouth, take: look.take, read: { [look] in
                areAsked.resolve(true)
                let reading = if let lipsEnd {
                    await scope.inTime(upTo: scope.clock.now.duration(to: lipsEnd)) { await looking.value }
                } else {
                    await looking.value
                }
                return !Task.isCancelled && look.isWanted ? reading : nil
            }, sawNobody: look.sawNobody, left: look.left,
                hasHeard: { heard.resolve($0) }, settledMatch: look.settledMatch
            )
            let began = scope.clock.now
            let decided = await look.decide(in: scope, upTo: ordinary, orWhileSeen: wait) {
                await listeners.sentence(
                    first: recognized.text, second: second.map(\.text).joined(separator: " "),
                    times: [TwoReaders.words(of: recognized), second],
                    isAlone: isAlone, isProven: isProven, isLost: mayBeLost,
                    othersWereLouder: signs.othersWereLouder && !signs.isOfOneMicrophone, look: seen, in: samples
                )
            }
            // Where nobody would have waited, they weren't too late.
            if decided?.lips == nil, !mayBeLost, !(isAlone && isProven && earsAgree),
               areAsked.currentValue == true, camera.currentValue != false, look.isWanted,
               began.duration(to: scope.clock.now) >= (lipsEnd == nil ? wait : wait - toChoose) {
                look.cameTooLate()
            }
            // The next dictation is said, or the camera is off: the ears had their say already.
            if let said = decided ?? heard.currentValue, let words = keeping(said.text) {
                let waited = asked.duration(to: .now)
                var lips = said.lips
                if mayBeLost {
                    begins()
                    lips?.without = recognized.text
                }
                if lips != nil, firstWords > 0, source.language(of: recognized.text) != .english {
                    // Nobody would have asked the second one.
                    lips?.without = recognized.text
                } else if lips != nil, lips?.without == nil {
                    lips?.without = withoutLips(second).words(orFirst: recognized.text)
                }
                return .text(words, waited: waited, byMouth: said.byMouth, lips: lips)
            }
        }
        if mayBeLost { return .notAsked }
        if look == nil, let answer = await withTheVoice(second) { return answer }
        return withoutLips(second)
    }

    /// The first one writes a French whisper as English now and then. Where the person tries
    /// `WhisperTongue`, the second one says first which language it hears.
    private nonisolated static func anotherTongue(
        in samples: [Float], of first: ASRResult, by source: SecondEarSource, scope: TakeScope,
        until end: ContinuousClock.Instant
    ) async -> String? {
        guard source.tongue != nil, let listener = source.whisperVoice,
              let voice = await scope.whisperVoice(samples: samples, limit: ContinuousClock.now.duration(to: end), by: listener),
              WhisperMode.assess(hasWhisperedMark: true, steps: voice.whisperSteps).isActive,
              let text = await whisperedTongue(
                  in: samples, first: first.text, voice: voice, source: source, scope: scope, until: end, door: .open
              ),
              WhisperMode.decide(
                  hasWhisperedMark: true, steps: voice.whisperSteps, firstText: first.text, secondText: text
              ).source == .second else { return nil }
        return text
    }
}
