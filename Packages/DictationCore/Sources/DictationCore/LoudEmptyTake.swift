import Foundation

/// Whether a take that Voice Lock left without a word was likely spoken by the
/// owner in a loud room, so the person should be told that the recording is in
/// History and can be read again without the Lock.
///
/// Pure numbers, no sound. Both numbers come from Voice Lock's 80 ms rows of
/// the half-cleaned mix (`HalfCleaned`): the loudest fifth (`TaughtEnglish.loudest`)
/// and the mean voiced likeness (`TaughtEnglish.likeness`).
///
/// **The numbers were chosen on practice takes.** Another number is another rule.
public enum LoudEmptyTake {
    /// Minimum owner likeness in the loudest fifth of voiced steps.
    public static let leastLoudest: Float = 0.12
    /// Minimum mean voiced owner likeness across the cleaned mix (`TaughtEnglish.likeness`).
    public static let leastLikeness: Double = 0.10

    /// Whether the card should be shown for this wordless take.
    ///
    /// Returns `true` only when Voice Lock left the take empty, could check
    /// voices, the recording was kept in History (not temporary-until-quit),
    /// it was not an accidental short tap, something stood out from the room, and
    /// both cleaned-mix numbers say the owner probably spoke. In a room without a
    /// voice those two are made of noise, and can say so, too.
    public static func shouldShowCard(
        kept: Bool,
        leftOutByLock: Bool,
        lockCouldNotCheck: Bool,
        isTap: Bool,
        historyEndsWithApp: Bool = false,
        isOnlyTheRoom: Bool = false,
        cleanedMixVoice: LeadingEarSource.Voice?
    ) -> Bool {
        guard kept, leftOutByLock, !lockCouldNotCheck, !isTap, !historyEndsWithApp, !isOnlyTheRoom,
              let voice = cleanedMixVoice else {
            return false
        }
        return ownerLikelySpoke(in: voice)
    }

    /// Whether the two Voice Lock numbers of the cleaned mix say the owner
    /// probably spoke: loudest fifth >= 0.12 AND `TaughtEnglish.likeness` >= 0.10.
    public static func ownerLikelySpoke(in voice: LeadingEarSource.Voice) -> Bool {
        guard !voice.lock.isEmpty,
              voice.lock.count.isMultiple(of: VoiceCleaning.markStride),
              voice.lock.allSatisfy(\.isFinite),
              let loudest = TaughtEnglish.loudest(in: voice), loudest.isFinite,
              let likeness = TaughtEnglish.likeness(of: voice), likeness.isFinite else {
            return false
        }
        return loudest >= leastLoudest && likeness >= leastLikeness
    }

    /// Order in which installed unlocked helpers should be asked when Voice 5.1
    /// returned no words on an explicit "Transcribe anyway" retry.
    public static func helperOrder(
        entryLanguage: String?,
        lastConfirmed: SecondEar.Language?,
        installed: Set<SecondEar.Language>
    ) -> [SecondEar.Language] {
        let preferred: SecondEar.Language?
        if let entryLanguage, !entryLanguage.isEmpty {
            preferred = SecondEarOffer.known(from: [entryLanguage]).first
        } else {
            preferred = nil
        }
        let order: [SecondEar.Language]
        switch preferred ?? lastConfirmed {
        case .english: order = [.english, .russian]
        case .russian, nil: order = [.russian, .english]
        }
        return order.filter { installed.contains($0) }
    }

    /// Whether text written by an unlocked helper for `language` counts as
    /// spoken words in that helper's language.
    ///
    /// The Russian helper writes English in Latin letters, so its output only
    /// counts when it carries Russian Cyrillic (`SecondEar.asks`). The English
    /// helper's output counts when it has spoken words and no Russian letters.
    public static func acceptsHelperText(_ text: String, for language: SecondEar.Language) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, EmptyTakeFallback.hasSpokenContent(trimmed) else { return false }
        switch language {
        case .russian:
            return SecondEar.asks(trimmed)
        case .english:
            return !SecondEar.hasRussianLetter(trimmed) && TaughtEnglish.hasWords(trimmed)
        }
    }

    /// The words of a whisper that Voice Lock left blank: `own`, which Voice 5.1 wrote without
    /// the Lock, or those of the helper for its language, which hears whispers far better,
    /// beside other people most of all.
    ///
    /// The Russian one knows no other language, so a sentence with an English word in it stays
    /// as it is. So does one of which the helper has less than half.
    ///
    /// `besidePeople` is a take in which only the aimed microphones heard a whisper, because the
    /// others in the room are in it, too. Voice 5.1 writes some of their words, and so does the
    /// English helper. The Russian one writes the whisper alone, so there it is the Russian
    /// one's words or none.
    public static func whisper(
        _ own: String, besidePeople: Bool = false, seconds: Double = .infinity,
        isEnglish: (String) -> Bool, isolation: isolated (any Actor)? = #isolation,
        helper: (SecondEar.Language) async -> String?
    ) async -> String? {
        guard let language = SecondEar.language(of: own, isEnglish: isEnglish), !besidePeople || language == .russian,
              language != .russian || !own.contains(where: { $0.isASCII && $0.isLetter }),
              let helped = await helper(language), acceptsHelperText(helped, for: language),
              EnglishEyesRule.says(helped, seconds: seconds),
              2 * TwoReaders.wordCount(helped) >= TwoReaders.wordCount(own) else { return besidePeople ? nil : own }
        return helped
    }

    /// Reads `samples` in bounded pieces of at most `chunkSize` samples without
    /// Voice Lock.
    ///
    /// Returns `nil` if any piece fails (`nil`) or the task is cancelled, so an
    /// incomplete reading is never treated as final. An empty piece is kept as
    /// silence; if no piece contains words, returns `nil`.
    public static func readInPieces(
        _ samples: [Float],
        chunkSize: Int = SecondEarSource.longestTake,
        isolation: isolated (any Actor)? = #isolation,
        readPiece: ([Float]) async -> String?
    ) async -> String? {
        guard !samples.isEmpty, chunkSize > 0 else { return nil }
        var parts: [String] = []
        var start = 0
        while start < samples.count {
            guard !Task.isCancelled else { return nil }
            let end = min(start + chunkSize, samples.count)
            let slice = (start == 0 && end == samples.count) ? samples : Array(samples[start..<end])
            guard let piece = await readPiece(slice) else { return nil }
            guard !Task.isCancelled else { return nil }
            let trimmed = piece.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { parts.append(trimmed) }
            start = end
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    /// Generous per-helper deadline for an explicit "Transcribe anyway"
    /// retry: 10 seconds plus 1 second per 2 seconds of 16 kHz audio.
    public static func helperRetryDeadline(forSamples sampleCount: Int) -> Duration {
        .seconds(10) + .seconds(Double(max(0, sampleCount)) / 32_000)
    }

    /// Generous deadline for the first reader (Voice 5.1) on any History retry:
    /// 15 seconds plus 1 second per 2 seconds of audio.
    public static func firstReaderRetryDeadline(forDuration seconds: TimeInterval?) -> Duration {
        let duration = seconds.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 0
        return .seconds(15) + .seconds(duration / 2)
    }

    /// Refused sound for a History "Read it again" helper pass.
    ///
    /// When Voice Lock still applies (`!withoutVoiceLock` and either the take was
    /// recorded under the Lock or the Lock is on for a wordless take), the whole
    /// recording is refused to untimed helpers. An explicit "Read again without
    /// the Lock" (`withoutVoiceLock == true`) refuses nothing.
    public static func refusedForHistoryRetry(
        sampleCount: Int,
        withoutVoiceLock: Bool,
        hasVoiceLockKey: Bool,
        entryIsEmpty: Bool,
        isVoiceLockActive: Bool
    ) -> RefusedSound {
        guard !withoutVoiceLock, hasVoiceLockKey || (entryIsEmpty && isVoiceLockActive) else {
            return .none
        }
        return .whole(sampleCount)
    }

    /// Asks each installed helper in `order` without Voice Lock, bounding every
    /// helper by `deadline` so a stalled reader falls through to the next helper
    /// instead of leaving History retries busy indefinitely.
    public static func readWithHelpers(
        order: [SecondEar.Language],
        leavesYoOut: Bool = false,
        deadline: Duration,
        refused: RefusedSound = .none,
        sound: Range<Int>? = nil,
        read: @escaping @Sendable (SecondEar.Language) async -> String?
    ) async -> String? {
        let door = SecondReadingDoor(refused)
        let heard = sound ?? (0..<0)
        guard deadline > .zero, door.allowsAll(of: heard) else { return nil }
        for language in order {
            guard !Task.isCancelled else { return nil }
            let raw = try? await withTranscriptionDeadline(deadline) {
                await read(language)
            }
            guard !Task.isCancelled else { return nil }
            guard let raw else { continue }
            let text = (language == .russian && leavesYoOut)
                ? raw.replacing("\u{0451}", with: "\u{0435}").replacing("\u{0401}", with: "\u{0415}")
                : raw
            if acceptsHelperText(text, for: language), let admitted = door.admit(untimed: text, heard: heard) {
                return admitted
            }
        }
        return nil
    }
}
