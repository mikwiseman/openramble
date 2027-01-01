import DictationCore
import Foundation
import LocalASR

// The first minutes with Ramble are played, not read: every scene asks for one
// thing, and Ramble answers. What comes next is decided here, out of what
// this Mac can do by now.

/// One moment of the walk around Ramble, in the order they come.
enum AroundScene: CaseIterable, Hashable, Sendable {
    case hello
    /// The microphone, asked for when it has something to do.
    case say
    /// macOS calls it Accessibility.
    case typing
    /// The speech model is still on its way, and nothing goes on without it.
    case wait
    /// The first sentence, held and spoken.
    case key
    /// The same key, only quietly.
    case whisper
    /// The last try, or the invitation to read if the voice isn't known yet.
    case nearby
    /// A separate visit from the guide.
    case languages
    /// A whisper with the camera on. Nobody
    /// comes here by walking: "Try it" leads here, once the lips can be read.
    case lips
    /// Six lines, three of them whispered, and Ramble knows the person. The switch of the
    /// lips leads here where it doesn't yet.
    case reading
    /// Sixteen lines are read aloud, and Ramble learns the lips that say them. Only
    /// the page before leads here.
    case teachLips
    /// The way out. It has no page of its own.
    case over
}

/// What this Mac and this person have by now.
struct AroundFacts: Equatable, Sendable {
    var hearsYou = false
    var typesForYou = false
    /// The speech model is here.
    var knowsTheWords = false
    var canTeach = false
    var knowsVoice = false
    var canVisitCafe = false

    var third: Discovery.Third? {
        Discovery.third(ready: isReady, canTeach: canTeach, knowsVoice: knowsVoice, canVisitCafe: canVisitCafe)
    }

    func trying(_ scene: AroundScene) -> WindowRequest {
        guard hearsYou else { return .setting(.permissions) }
        return knowsTheWords ? .tryIt(scene) : .setting(.speechModel)
    }

    /// Nothing stands between the person and a dictation but the key.
    var isReady: Bool { hearsYou && knowsTheWords }
    /// Ready to finish the first-run walk directly into Home: microphone,
    /// speech model, and typing permission are all in place. Without typing
    /// permission, ending the walk opens the setup checklist instead.
    var canFinishOnboarding: Bool { isReady && typesForYou }
}

/// Whether the walk may leave the download scene and ask for the first
/// sentence.
///
/// The first warm-up of the engine blocks key presses until it finishes.
/// Waiting here only while that warm-up is actively running lets a CPU-only
/// Mac finish loading before inviting the person to hold the key, without
/// stranding setup when an unloaded engine is resting.
enum AroundWait {
    static func canAdvance(
        modelReady: Bool,
        isEngineReady: Bool,
        hasEngineBeenReady: Bool,
        isPreparingEngine: Bool
    ) -> Bool {
        guard modelReady else { return false }
        if isEngineReady || hasEngineBeenReady { return true }
        return !isPreparingEngine
    }

    /// Reassurance shown under the bar while the speech model downloads.
    static func downloadingNote(for state: ModelState) -> String? {
        guard case .downloading = state else { return nil }
        return L10n.tr("You can keep working. The download won’t be interrupted.")
    }

    /// Whether the download step offers a secondary Cancel button.
    static func offersCancel(acts: [ModelStatus.Action]) -> Bool {
        acts.contains(.cancel)
    }

    /// While the speech model downloads and the small speaker model is already
    /// on disk, the person can teach their voice for "Only me" instead of
    /// staring at a progress bar.
    static func offersVoiceLesson(
        modelState: ModelState,
        isDiarizationAvailable: Bool,
        diarizationState: ModelState,
        microphoneGranted: Bool,
        knowsVoice: Bool
    ) -> Bool {
        guard isDiarizationAvailable,
              diarizationState.isReady,
              microphoneGranted,
              !knowsVoice
        else { return false }
        switch modelState {
        case .downloading, .verifying: return true
        case .notInstalled, .ready, .deleting, .failed, .repairRequired: return false
        }
    }

    /// While the speech model downloads or verifies, show the dictation key so
    /// the person can locate, test pressing, or change it before their first
    /// sentence.
    static func showsKeyPractice(for state: ModelState) -> Bool {
        switch state {
        case .downloading, .verifying: true
        case .notInstalled, .ready, .deleting, .failed, .repairRequired: false
        }
    }
}

/// Where the person is on the walk. Nobody comes past the same scene twice, and
/// what cannot be played is not shown.
struct AroundWalk: Equatable, Sendable {
    private(set) var scene = AroundScene.hello
    private(set) var seen: Set<AroundScene> = []
    /// Somebody came only to try something, from Home or from Settings, and goes
    /// back there afterwards.
    let isTrial: Bool
    /// Whoever begins further on has seen what comes before.
    init(at scene: AroundScene = .hello) {
        self.scene = scene
        seen = Set(AroundScene.allCases.prefix { $0 != scene })
        isTrial = false
    }

    /// Only this one.
    init(trying scene: AroundScene) {
        self.scene = scene
        seen = Set(AroundScene.allCases).subtracting([scene])
        isTrial = true
    }

    /// Permissions and the download prepare the first try. A single visit has no tour.
    func progress(_ facts: AroundFacts) -> [Int]? {
        guard !isTrial, scene != .over else { return nil }
        let third = facts.canVisitCafe || facts.canTeach && !facts.knowsVoice || scene == .nearby
        return [scene == .nearby ? 3 : scene == .whisper ? 2 : 1, third ? 3 : 2]
    }

    /// On to the next scene that can be played now.
    mutating func goOn(_ facts: AroundFacts) {
        seen.insert(scene)
        scene = AroundScene.allCases.first { !seen.contains($0) && isOpen($0, facts) } ?? .over
    }

    /// Nothing comes after this but the way out.
    func isLast(_ facts: AroundFacts) -> Bool {
        var next = self
        next.goOn(facts)
        return next.scene == .over
    }

    private func isOpen(_ scene: AroundScene, _ facts: AroundFacts) -> Bool {
        switch scene {
        case .hello: true
        case .say: !facts.hearsYou
        case .typing: !facts.typesForYou
        case .wait: !facts.knowsTheWords
        case .key, .whisper: facts.isReady
        case .nearby: facts.third != nil
        case .languages: false
        case .lips, .reading, .teachLips, .over: false
        }
    }
}

/// Whether somebody said hello. The microphone brings a loudness and nothing
/// more is asked of it: what was said is thrown away.
struct AroundHearing: Equatable, Sendable {
    /// Over this it is a voice near the Mac and not the room, on the scale that
    /// also moves the reeds: about -43 dBFS.
    static let voice = 0.2
    /// A short "hello". A key that clicks is over long before.
    static let enough = 0.35

    private var spoken: TimeInterval = 0
    private var last: TimeInterval?
    var isHeard: Bool { spoken >= Self.enough }

    mutating func hear(_ loudness: Double, at time: TimeInterval) {
        if let last, loudness >= Self.voice { spoken += min(0.2, max(0, time - last)) }
        last = time
    }
}

/// A line out of which the wind takes words.
struct WindLine: Hashable, Sendable {
    enum Fate: Hashable, Sendable {
        case stays
        /// Flies off.
        case goes
        /// Stands there only after the others are gone.
        case comes
    }

    struct Word: Hashable, Sendable {
        let text: String
        let fate: Fate
    }

    let words: [Word]

    /// Everything that was heard, and what is left of it in the end. What stays
    /// stands there as it is written in the end, comma and capital included.
    init(heard: String, written: String) {
        let heard = heard.split(whereSeparator: \.isWhitespace).map(String.init)
        let written = written.split(whereSeparator: \.isWhitespace).map(String.init)
        let from = heard.map(Self.letters), to = written.map(Self.letters)
        // The longest run of words that both have, counted from the end.
        var longest = Array(repeating: Array(repeating: 0, count: to.count + 1), count: from.count + 1)
        for row in from.indices.reversed() {
            for column in to.indices.reversed() {
                longest[row][column] = from[row] == to[column] && !from[row].isEmpty
                    ? longest[row + 1][column + 1] + 1
                    : max(longest[row + 1][column], longest[row][column + 1])
            }
        }
        var words: [Word] = []
        var row = 0, column = 0
        while row < from.count || column < to.count {
            if row < from.count, column < to.count, from[row] == to[column], !from[row].isEmpty {
                words.append(Word(text: written[column], fate: .stays))
                row += 1
                column += 1
            } else if row < from.count, column == to.count || longest[row + 1][column] >= longest[row][column + 1] {
                words.append(Word(text: heard[row], fate: .goes))
                row += 1
            } else {
                words.append(Word(text: written[column], fate: .comes))
                column += 1
            }
        }
        self.words = words
    }

    /// The wind has nothing to do here.
    var isCalm: Bool { words.allSatisfy { $0.fate == .stays } }
    /// Something was said that is not there in the end.
    var letsGo: Bool { words.contains { $0.fate == .goes } }
    /// Something is there in the end that stood nowhere before.
    var brings: Bool { words.contains { $0.fate == .comes } }
    /// Only those.
    var arrivals: String { words.filter { $0.fate == .comes }.map(\.text).joined(separator: ", ") }
    var before: String { words.filter { $0.fate != .comes }.map(\.text).joined(separator: " ") }
    var after: String { words.filter { $0.fate != .goes }.map(\.text).joined(separator: " ") }
    /// By its own words, whatever the language of the window: English stays English in Hebrew.
    var runsRightToLeft: Bool { (letsGo ? before : after).runsRightToLeft }

    private static func letters(_ word: String) -> String {
        String(word.lowercased().filter { $0.isLetter || $0.isNumber })
    }
}

/// What the lips did in a whisper that was said to the pad. Only what is known
/// is said: which words are other ones because of them, and not which are right.
enum LipsTold: Hashable, Sendable {
    /// Some words stand there only because of them.
    case brought
    /// None came, and some are gone.
    case tookAway
    case nothing
    /// They had no say. Nil where nobody can tell the person what to change.
    case without(LipsReport.Obstacle?)

    /// `report` is what became of the camera in the same take.
    init(isWhispered: Bool, sawLips: Bool, line: WindLine?, report: LipsReport? = nil) {
        self = if sawLips {
            line?.brings == true ? .brought : line?.letsGo == true ? .tookAway : .nothing
        } else if let report {
            // They were read, and the ears had it already.
            report.outcome == .noSay && (report.isCameraOpen || !report.isCameraKnown) ? .nothing : .without(report.obstacle)
        } else {
            .without(isWhispered ? nil : .aloud)
        }
    }

    var isDone: Bool { if case .without = self { false } else { true } }
}
