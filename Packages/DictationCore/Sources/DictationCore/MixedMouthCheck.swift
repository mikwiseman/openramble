import Foundation

/// Private spoken-English trial. The raw microphone and the exact half-cleaned
/// signal are scored against one film. A changed profile invalidates both.
public struct MixedMouthCheck: Sendable {
    public typealias Encode = @Sendable ([Float], LeadingEarSource.Voice) async -> EncoderTapFrames?
    let encode: Encode
    public let isCurrent: @Sendable () -> Bool
    let allowed: @MainActor @Sendable () -> Bool

    public init(
        isCurrent: @escaping @Sendable () -> Bool,
        allowed: @escaping @MainActor @Sendable () -> Bool,
        encode: @escaping Encode
    ) {
        self.isCurrent = isCurrent
        self.allowed = allowed
        self.encode = encode
    }

    static func complete(_ voice: LeadingEarSource.Voice, frames: Int) -> Bool {
        voice.mark.count == 256 && voice.mark.allSatisfy(\.isFinite)
            && voice.mark.reduce(0.0, { $0 + Double($1) * Double($1) }) > 1e-12
            && frames >= EnglishEyesRule.minimumFaceSteps
            && voice.lock.count == frames * 4 && voice.lock.allSatisfy(\.isFinite)
    }
}

/// A proposal has no right to insert. Keep the Mac's ordinary decision, review
/// and recovery paths. Only a still-current, nonempty reading can be refined.
struct MixedMouthOffer: Sendable {
    let words: String
    let samples: [Float]
    let check: MixedMouthCheck
    let score: @Sendable () async -> Float?

    // An estimate on recorded speech cannot authorize a different amount,
    // unit or instruction. Abstain whenever either reading contains one.
    private static let keep = Set("""
    no not never none neither nor without unless if except only until cannot
    zero one two three four five six seven eight nine ten eleven twelve thirteen
    fourteen fifteen sixteen seventeen eighteen nineteen twenty thirty forty fifty
    sixty seventy eighty ninety hundred thousand million billion trillion first second
    third half double twice once percent dollar dollars euro euros pounds rubles
    """.split(whereSeparator: \.isWhitespace).map(String.init))

    static func safeToChange(_ text: String) -> Bool {
        guard !text.contains(where: { $0.isNumber || $0.unicodeScalars.contains { $0.properties.generalCategory == .currencySymbol } }),
              !text.contains(where: { "%+-@/\\_=".contains($0) }) else { return false }
        let parts = text.lowercased().replacingOccurrences(of: "’", with: "'").split { !$0.isLetter && $0 != "'" }
        return parts.allSatisfy { !keep.contains(String($0)) && !$0.hasSuffix("n't") }
    }

    // A cleaner can change a condition or a name without changing a single
    // number. Protect their order both before and after the text pipeline.
    private static let qualifiers = Set("""
    nope yes all or and instead before after must should would can may maybe
    might please tonight today tomorrow yesterday now later next last again
    second seconds minute minutes hour hours day days week weeks month months
    year years per times kg grams pound yen cents usd eur rub
    monday tuesday wednesday thursday friday saturday sunday
    """.split(whereSeparator: \.isWhitespace).map(String.init))

    static func protectedWords(in text: String) -> [String] {
        let trim = CharacterSet(charactersIn: ".,!?…:;()[]“”\"")
        return text.split(whereSeparator: \.isWhitespace).compactMap { item in
            let word = item.trimmingCharacters(in: trim)
            let key = word.lowercased()
            if qualifiers.contains(key) { return key }
            if word != "I" && word.contains(where: \.isUppercase)
                || word.contains(where: { ".#&".contains($0) }) { return word }
            return nil
        }
    }

    func improve(
        _ original: TextPipeline.Run, spoken: String, door: SecondReadingDoor, pipeline: any TextProcessing,
        cleaner: any VoiceCleanerTakeRunning, review: Bool, scope: TakeScope
    ) async -> TextPipeline.Run? {
        let seconds = Double(samples.count) / 16_000
        guard original.output.command == nil, !original.output.text.isEmpty,
              door.allowsAll(of: samples.indices), let alternative = door.admit(untimed: words, heard: samples.indices),
              EnglishWhisperGate.allows(alternative, over: spoken, seconds: seconds),
              Self.safeToChange(spoken), Self.safeToChange(alternative), Self.safeToChange(original.output.text),
              Self.protectedWords(in: spoken) == Self.protectedWords(in: alternative),
              !Task.isCancelled, check.isCurrent(), await check.allowed() else { return nil }
        return await scope.inTime(upTo: .milliseconds(150)) {
            guard let match = await score(), match.isFinite, match >= 0.4, !Task.isCancelled else { return nil }
            // Ordinary camera winners are exempt from review. A disputed
            // reading must also independently meet the speaker preference.
            if review {
                guard let likeness = await cleaner.likeness(of: samples),
                      likeness.isFinite, likeness >= OtherVoice.leastLikeness else { return nil }
            }
            let candidate = pipeline.run(alternative)
            guard !Task.isCancelled, check.isCurrent(), cleaner.isOwnerValid, await check.allowed(),
                  candidate.output != original.output, Self.safeToChange(candidate.output.text),
                  Self.protectedWords(in: original.output.text) == Self.protectedWords(in: candidate.output.text),
                  SecondEarSource.mayReplace(original, of: spoken, by: candidate),
                  LipWordCountGuard.default.allows(lipsText: candidate.output.text, withoutLipsText: original.output.text),
                  LipWordCountGuard.default.allows(lipsText: original.output.text, withoutLipsText: candidate.output.text)
            else { return nil }
            return candidate
        }
    }
}
