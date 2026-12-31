/// The lips of somebody whose voice Ramble was never taught.
extension LipListeners {
    /// Hardly ever are so many letters the same by chance, where somebody else is in the picture.
    private static let somebodysLips = 0.3

    /// Whether they can have a say there. Alone nobody needs them, and a longer film is read in stretches: over
    /// so many of them guesses win against ears that hardly know themselves.
    static func mayHelpSomebodyNew(_ signs: AimSigns, in samples: [Float]) -> Bool {
        !signs.isAlone && Double(samples.count) <= LipReadingPolicy.longestTakeSeconds * 16_000
    }

    /// The sentence of a whisper beside others. `free` is what the English model heard of everybody,
    /// `following` what it heard while it followed the person's last whisper or the average one
    /// (`LastWhisper`), and that takes the place of Voice Lock's in `LipTeam`. `ears` is what is written
    /// without the lips. Nil where they have no say.
    ///
    /// Nobody can tell whose voice it was, so nobody can tell either whether the lips are a stranger's. They
    /// count where they say what an ear heard, in this take or in one of the last minutes (`KnownMouth.lasts`).
    /// For later takes only the reading that followed the whisper speaks for them, or a free one that is the
    /// same. Where nobody was followed, both readers may have heard a colleague who talks into the picture.
    ///
    /// Somebody else can lean into the picture meanwhile. Their lips have hardly a letter in common with what
    /// the ears heard, and trusted all the same they spoiled nearly every sentence. So then the ears are believed,
    /// except where `othersWereLouder`: there it was most likely a colleague whom they heard.
    func sentenceOfSomebodyNew(
        free: String, following: String?, ears: String?, look: LipLook, othersWereLouder: Bool, in samples: [Float]
    ) async -> Said? {
        let followed = possible(following, in: samples)
        guard let seen = await look.read(), !Task.isCancelled, look.isWanted,
              seen.parts.isEmpty, !seen.sentence.isEmpty else { return nil }
        let isTheSame = followed.map { LipTeam.isNearly(free, $0) } ?? false
        guard look.mouth.mayCount(lips: seen.sentence, heard: followed ?? free, throughLock: followed != nil)
                || look.mouth.mayCount(lips: seen.sentence, heard: free, throughLock: isTheSame)
                || look.mouth.isKnown() else { return nil }
        let agreement = max(LipTeam.agreement(seen.sentence, free), LipTeam.agreement(seen.sentence, followed ?? ""))
        guard agreement >= Self.somebodysLips || othersWereLouder else { return nil }
        // Where nobody was followed, the free reading speaks for the person.
        let texts = [free, followed ?? (following == nil ? free : ""), seen.sentence]
        async let judged = judge(texts, samples)
        async let looked = seen.chances(texts)
        guard let english = await judged, let lips = await looked,
              english.count == texts.count, lips.count == texts.count, !Task.isCancelled else { return nil }
        let said = texts.indices.map { LipTeam.Sentence(texts[$0], lips: lips[$0], english: english[$0].chances) }
        let chosen: String? = switch LipTeam.choose(
            locked: said[1], english: said[0], lips: said[2], likeness: 0, by: .somebodyNew
        ) {
        case .english?: free
        case .locked?, .following?: texts[1]
        case .lips?: english[2].written.isEmpty ? seen.sentence : english[2].written
        case nil: nil
        }
        guard let chosen = possible(chosen, in: samples),
              seen.gap < Self.aWord || !Self.isOnlyAPart(chosen, of: ears) else { return nil }
        return Said(
            text: chosen, byMouth: false, lips: .init(without: ears, english: [free] + (followed.map { [$0] } ?? []))
        )
    }
}
