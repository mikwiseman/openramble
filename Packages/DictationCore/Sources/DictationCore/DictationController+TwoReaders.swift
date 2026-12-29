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
    /// Voice Lock heard none of the person's words beside somebody else. Nothing is
    /// written, and nobody looks for words again: they could only be the other one's.
    case blank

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
    /// Reads an English whisper the second time and decides between the two readings.
    ///
    /// A take spoken aloud goes on as ever: the second one has its own rule there.
    /// `look` is what the camera saw of a whisper; the lips are read beside the second one.
    /// `isProven`: the voice alone has shown that it is the person's whisper.
    nonisolated static func readTwice(
        _ signs: AimSigns, recognized: ASRResult, samples: [Float], by source: SecondEarSource,
        mayRead: Bool = true, expectsEnglish: Bool, scope: TakeScope, look: LipLook? = nil, isProven: Bool = true,
        begins: @Sendable () -> Void
    ) async -> TwiceRead {
        // Three dots are no word.
        let firstWords = TwoReaders.wordCount(recognized.text)
        let isEnglish = source.language(of: recognized.text) == .english
        guard let sure = source.sureEnglish, samples.count <= SecondEarSource.longestTake,
              signs.isWhisper || signs.isNobody(firstWords: firstWords),
              // Three words or fewer don't say which language they are in.
              firstWords == 0 || SecondEar.mayBeShortEnglish(recognized.text) ? expectsEnglish : isEnglish else {
            return .notAsked
        }
        let look = mayRead && signs.isWhisper && source.lipListeners != nil ? look : nil
        let route = TwoReaders.route(signs, firstWords: firstWords)
        if route == .nobody { return .nobody }
        // Only the lips can tell the person's words from a neighbour's where the first one wrote nothing.
        // After a gap in the sound nobody reads it again, but a refusal stands.
        let unasked: TwiceRead? = switch route {
        case .blank: .blank
        case .today: .notAsked
        case .nobody, .second: mayRead && isEnglish ? nil : .notAsked
        }
        if look == nil, let unasked { return unasked }
        begins()
        let asked = ContinuousClock.now, limit = source.limit(samples.count)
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
        /// What the two readings say on their own.
        func withoutLips(_ second: [TwoReaders.Word]) -> TwiceRead {
            if let unasked { return unasked }
            guard let text = TwoReaders.text(firstWords: firstWords, second: second), EmptyTakeFallback.hasSpokenContent(text),
                  EnglishEyesRule.says(text, seconds: Double(samples.count) / 16_000),
                  let kept = keeping(text) else { return .first }
            return .text(kept, waited: asked.duration(to: .now))
        }
        let second = await scope.inTime(upTo: limit) { await sure(samples) }
        // Who had no time for it now isn't asked the same a second time.
        guard let second else {
            let hadTime = asked.duration(to: .now) < limit
            if !hadTime { look?.cameTooLate() }
            if let unasked { return unasked }
            return hadTime ? .notAsked : .first
        }
        if let looking, var look, let listeners = source.lipListeners {
            look.sawNobody = { camera.currentValue == false }
            let isAlone = max(signs.whisperAlone, signs.voiceAlone) >= 0.5
            let ordinary = limit - asked.duration(to: .now)
            let wait = LipPatience.wait(ordinary: ordinary, left: look.left(), isAlone: isAlone, isProven: isProven)
            let lipsEnd = wait > ordinary ? scope.clock.now + wait - LipPatience.toChoose : nil
            let heard = ReadyLatch<LipListeners.Said>(), areAsked = ReadyLatch<Bool>()
            let seen = LipLook(mouth: look.mouth, read: { [look] in
                areAsked.resolve(true)
                let reading = if let lipsEnd {
                    await scope.inTime(upTo: scope.clock.now.duration(to: lipsEnd)) { await looking.value }
                } else {
                    await looking.value
                }
                return !Task.isCancelled && look.isWanted ? reading : nil
            }, sawNobody: look.sawNobody, hasHeard: { heard.resolve($0) })
            let began = scope.clock.now
            let decided = await look.decide(in: scope, upTo: ordinary, orWhileSeen: wait) {
                await listeners.sentence(
                    first: recognized.text, second: second.map(\.text).joined(separator: " "),
                    isAlone: isAlone, isProven: isProven, look: seen, in: samples
                )
            }
            if decided?.lips == nil, areAsked.currentValue == true, camera.currentValue != false, look.isWanted,
               began.duration(to: scope.clock.now) >= (lipsEnd == nil ? wait : wait - LipPatience.toChoose) {
                look.cameTooLate()
            }
            // The next dictation is said, or the camera is off: the ears had their say already.
            if let said = decided ?? heard.currentValue, let words = keeping(said.text) {
                let waited = asked.duration(to: .now)
                var lips = said.lips
                if lips != nil, firstWords > 0, source.language(of: recognized.text) != .english {
                    // Nobody would have asked the second one.
                    lips?.without = recognized.text
                } else if lips != nil, lips?.without == nil {
                    lips?.without = withoutLips(second).words(orFirst: recognized.text)
                }
                return .text(words, waited: waited, byMouth: said.byMouth, lips: lips)
            }
        }
        return withoutLips(second)
    }
}
