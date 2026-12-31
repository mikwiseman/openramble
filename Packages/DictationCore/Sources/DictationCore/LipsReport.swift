import Foundation

/// What became of the camera and the lips in one take, for the Mac's own journal. It holds no
/// word and no picture: without it nobody can tell why the lips had no say.
public struct LipsReport: Sendable, Equatable {
    public enum Outcome: String, Codable, Error, CaseIterable {
        /// The three microphones weren't aimed: a long take, or another microphone.
        case notAimed = "not-aimed"
        case nobodySpoke = "nobody-spoke"
        case spokenAloud = "spoken-aloud"
        /// The better English model isn't here, and nothing is read twice without it.
        case noEnglishModel = "no-english-model"
        case anotherLanguage = "another-language"
        /// Another reason, like a take that was cancelled or heard without Voice Lock.
        case notAsked = "not-asked"
        case tooLate = "too-late"
        /// Longer than the reader takes (`LipReadingPolicy.longestWhisperSeconds`).
        case tooLong = "too-long"
        /// The camera went on and gave nothing.
        case noPictures = "no-pictures"
        /// The face wasn't there for half of what was said.
        case noFace = "no-face"
        /// Nobody can tell whose of them is the person's (`LipFilm`).
        case severalFaces = "several-faces"
        /// Never two at once, but the one there was gave way to one elsewhere or of another size.
        case faceJumped = "face-jumped"
        /// The reader's file couldn't be opened, or the Mac has no memory for it.
        case notOpen = "reader-not-open"
        /// The reader had the pictures and found no word in them.
        case noAnswer = "no-answer"
        /// Nobody was heard, and what the lips said was written (`OnlyLips`).
        case onlyLips = "only-lips"
        /// Nobody was heard, and the lips alone weren't clear enough for a guess.
        case notSure = "not-sure"
        /// They were asked, and the words were chosen without them.
        case noSay = "asked-no-say"
        case hadASay = "had-a-say"
    }

    /// What the camera saw. `face` is how much of the take showed one, `pictures` how many came
    /// in a second: few of them where it's dark. Nil while that isn't known.
    struct Sight: Sendable, Equatable {
        /// False while the camera hasn't answered. A take that is written very fast ends before that.
        var isKnown = true
        var isOpen = false
        var face: Double?
        var pictures: Int?
        /// How long after the key the first picture came, in seconds.
        var opened: Double?
        /// Why the reader had nothing to say.
        var problem: Outcome?
    }

    /// What decided about lips that were asked alone (`OnlyLips`), in numbers. It is only in `line`: the pictures are
    /// gone with the take, so nobody could look it up later.
    struct Alone: Sendable, Equatable {
        let sureness: Double
        /// How many different words they said.
        let words: Int
        let expectsEnglish: Bool

        init(_ said: LipReading, expectsEnglish: Bool) {
            (sureness, words, self.expectsEnglish) = (said.sureness, Set(OnlyLips.words(said.sentence)).count, expectsEnglish)
        }
    }

    public let isCameraOpen: Bool
    /// Nobody may say "no camera" where it only hadn't answered yet.
    public private(set) var isCameraKnown = true
    public let face: Double?
    public let pictures: Int?
    public let outcome: Outcome
    private(set) var alone: Alone?
    /// See `Sight`. Only in `line`: a camera that opens late is a reason why the lips said little.
    private(set) var opened: Double?

    public init(isCameraOpen: Bool, face: Double?, pictures: Int? = nil, outcome: Outcome) {
        (self.isCameraOpen, self.face, self.pictures, self.outcome) = (isCameraOpen, face, pictures, outcome)
    }

    /// Lips that were asked and had nothing to say have a reason of their own, which nobody
    /// knew who asked them.
    init(_ sight: Sight, _ outcome: Outcome, alone: Alone? = nil) {
        let wereAsked = outcome == .noSay || outcome == .tooLate && sight.problem != .noAnswer
        let missedCamera = !sight.isOpen && sight.problem == .noPictures && Self.blamesTheWhisper.contains(outcome)
        self.init(
            isCameraOpen: sight.isOpen, face: sight.face, pictures: sight.pictures,
            outcome: wereAsked || missedCamera ? sight.problem ?? outcome : outcome
        )
        (self.alone, opened, isCameraKnown) = (alone, sight.opened, sight.isKnown || sight.isOpen)
    }

    /// Nil without a camera, too.
    public var facePercent: Int? { isCameraOpen ? face.map { Int(($0 * 100).rounded()) } : nil }

    public var line: String {
        let face = isCameraKnown && !isCameraOpen ? "no" : facePercent.map { "\($0)%" } ?? "unknown"
        let camera = isCameraOpen ? "open" : isCameraKnown ? "no" : "unknown"
        let pictures = pictures.map { " pictures=\($0)/s" } ?? ""
        let opened = isCameraOpen ? opened.map { " opened=\(String(format: "%.1f", $0))s" } ?? "" : ""
        let alone = alone.map {
            " sure=\(String(format: "%.2f", $0.sureness)) different=\($0.words)\($0.expectsEnglish ? "" : " last=not-english")"
        } ?? ""
        return "lips camera=\(camera) face=\(face)\(pictures)\(opened) result=\(outcome.rawValue)\(alone)"
    }

    /// What the person can change, so that the lips have a say the next time.
    public enum Obstacle: Sendable, Equatable, CaseIterable {
        /// The lips' reader isn't on this Mac yet. No camera opens until then.
        case noReader
        /// The lips only help a whisper that is heard: without a sound nothing is written.
        case noSound
        /// Spoken aloud, which needs no lips.
        case aloud
        case noCamera
        case noFace
        case severalFaces
        /// The person moved too much.
        case moved
        case tooLong
        /// The face was there, but between two pictures the lips had moved on: a dark room, or a busy Mac.
        case tooFewPictures
        /// Without a sound, and the lips weren't clear enough.
        case unclear
        case notEnglish
        /// "More accurate English" isn't here.
        case noEnglishModel
        /// Too little of a voice in the sound of one microphone.
        case notAimed
        /// The Mac was too busy, or has no memory for the reader.
        case tooBusy
    }

    private static let blamesTheWhisper: [Outcome] = [.notSure, .nobodySpoke, .spokenAloud, .anotherLanguage]

    /// The camera was open and no face was in its pictures, or only for a moment.
    private var sawNobody: Bool { isCameraOpen && face.map { $0 < 0.05 } ?? false }

    /// A camera gives 30 a second and slows down to 15 in the dark, which lips can still be read from. With fewer, a busy
    /// Mac lost some of them.
    private static let fewestPictures = 15

    /// The camera had the person in the picture and gave too few of them to read lips from.
    var sawTooLittle: Bool { isCameraOpen && (face ?? 0) >= 0.5 && pictures.map { $0 < Self.fewestPictures } ?? false }

    /// Nil where they had a say, or where nobody can tell the person what to change.
    public var obstacle: Obstacle? {
        switch outcome {
        case .hadASay, .onlyLips: nil
        // Another way to whisper helps nobody whom the camera doesn't see.
        case _ where sawNobody && Self.blamesTheWhisper.contains(outcome): .noFace
        case .notSure where sawTooLittle, .noFace where sawTooLittle, .noAnswer where sawTooLittle: .tooFewPictures
        case .notSure: .unclear
        case .nobodySpoke: .noSound
        case .spokenAloud: .aloud
        case .noEnglishModel: .noEnglishModel
        case .anotherLanguage: .notEnglish
        case .notAimed: .notAimed
        case .tooLong: .tooLong
        case .noPictures: .noCamera
        case .noFace: .noFace
        case .severalFaces: .severalFaces
        case .faceJumped: .moved
        case .tooLate, .notOpen: .tooBusy
        case .notAsked, .noAnswer, .noSay: isCameraOpen || !isCameraKnown ? nil : .noCamera
        }
    }

    /// Why the lips can't be asked about this take, known as soon as the key is up.
    /// - Parameter isInPieces: too long to be aimed at in one go, so the signs stand for pieces of it.
    static func reason(_ signs: AimSigns?, isInPieces: Bool = false, hasEnglishModel: Bool) -> Outcome? {
        guard let signs else { return isInPieces ? .tooLong : .notAimed }
        if signs.isNobody(firstWords: 1) { return .nobodySpoke }
        if !signs.isWhisper { return signs.isOfOneMicrophone && signs.nobody >= 0.5 ? .notAimed : .spokenAloud }
        return hasEnglishModel ? nil : .noEnglishModel
    }

    /// What `readTwice` made of a whisper beside the camera.
    static func outcome(of read: TwiceRead, wereAsked: Bool, areLate: Bool, isAnotherLanguage: Bool) -> Outcome {
        if case .text(_, _, _, .some) = read { return .hadASay }
        if areLate { return .tooLate }
        if read == .nobody { return .nobodySpoke }
        if read == .notAsked, isAnotherLanguage { return .anotherLanguage }
        return wereAsked ? .noSay : .notAsked
    }
}
