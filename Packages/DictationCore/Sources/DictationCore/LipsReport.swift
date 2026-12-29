/// What became of the camera and the lips in one take, for the Mac's own journal. It holds no
/// word and no picture: without it nobody can tell why the lips had no say.
public struct LipsReport: Sendable, Equatable {
    public enum Outcome: String, Codable, Sendable, CaseIterable {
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
        /// They were asked, and the words were chosen without them.
        case noSay = "asked-no-say"
        case hadASay = "had-a-say"
    }

    /// What the camera saw. `face` is how much of the take showed one, nil while that isn't known.
    struct Sight: Sendable, Equatable {
        var isOpen = false
        var face: Double?
    }

    public let isCameraOpen: Bool
    public let face: Double?
    public let outcome: Outcome

    public init(isCameraOpen: Bool, face: Double?, outcome: Outcome) {
        (self.isCameraOpen, self.face, self.outcome) = (isCameraOpen, face, outcome)
    }

    init(_ sight: Sight, _ outcome: Outcome) {
        self.init(isCameraOpen: sight.isOpen, face: sight.face, outcome: outcome)
    }

    /// Nil without a camera, too.
    public var facePercent: Int? { isCameraOpen ? face.map { Int(($0 * 100).rounded()) } : nil }

    public var line: String {
        let face = facePercent.map { "\($0)%" } ?? "unknown"
        return "lips camera=\(isCameraOpen ? "open" : "no") face=\(isCameraOpen ? face : "no") result=\(outcome.rawValue)"
    }

    /// Why the lips can't be asked about this take, known as soon as the key is up.
    static func reason(_ signs: AimSigns?, hasEnglishModel: Bool) -> Outcome? {
        guard let signs else { return .notAimed }
        if signs.isNobody(firstWords: 1) { return .nobodySpoke }
        if !signs.isWhisper { return .spokenAloud }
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
