import Foundation

/// Counts how often the app's own way through the voice cleaner comes to the
/// right answers in `expected.jsonl` of the check folder.
///
/// Only the counting: no sound, no file and no model, so it runs anywhere.
/// `asr-bench check-cleaner` brings the measurements.
///
/// The marks were written down before anything was counted. Do not change them.
public struct VoiceCleanerCheck: Sendable, Equatable {
    /// The marks are out of 60: with more or fewer clips nothing passes.
    public static let clipsNeeded = 60
    public static let usedNeeded = 58
    public static let textNeeded = 50
    public static let shareNeeded = 57
    public static let likenessNeeded = 57
    /// How far `share` and a likeness may be from the right answer.
    public static let tolerance = 0.02

    public enum Reading: String, Decodable, Sendable {
        case plain, cleaned
    }

    /// One line of `expected.jsonl`.
    public struct Expected: Decodable, Sendable, Equatable {
        public let id: String
        /// Both paths start in the check folder.
        public let clip: String
        public let voice: String
        public let share: Double
        public let plain: String
        public let plainLikeness: Double
        /// Only where the clip was cleaned.
        public let cleaned: String?
        public let cleanedLikeness: Double?
        public let used: Reading

        /// The text that counts.
        public var text: String { used == .cleaned ? cleaned ?? "" : plain }

        private enum CodingKeys: String, CodingKey {
            case id, clip, voice, share, plain, cleaned, used
            case plainLikeness = "plain_likeness"
            case cleanedLikeness = "cleaned_likeness"
        }
    }

    /// What the app's own way gave for one clip.
    public struct Measured: Sendable, Equatable {
        public let used: Reading
        /// The text that counts.
        public let text: String
        public let share: Double?
        public let plainLikeness: Float?
        public let cleanedLikeness: Float?
        /// Cleaning began before the key went up.
        public let beganLive: Bool
        /// The optional work ran out of time. The plain reading counts.
        public let tooLate: Bool

        public init(
            used: Reading, text: String, share: Double?,
            plainLikeness: Float?, cleanedLikeness: Float?,
            beganLive: Bool = false, tooLate: Bool = false
        ) {
            self.used = used
            self.text = text
            self.share = share
            self.plainLikeness = plainLikeness
            self.cleanedLikeness = cleanedLikeness
            self.beganLive = beganLive
            self.tooLate = tooLate
        }
    }

    /// Says which line is wrong and never what is in it.
    public enum Failure: Error, Sendable, Equatable {
        case unreadableLine(Int)
        case sameIDTwice(Int)
        case noLines
    }

    public private(set) var clips = 0
    /// Clips that could not be run at all. They agree in nothing.
    public private(set) var notRun: [String] = []
    public private(set) var usedDiffers: [String] = []
    public private(set) var textDiffers: [String] = []
    public private(set) var shareDiffers: [String] = []
    public private(set) var likenessDiffers: [String] = []
    /// The same words, whatever the punctuation and the capitals. Shown beside
    /// the strict count and never decides.
    public private(set) var sameWords = 0
    public private(set) var beganLive = 0
    public private(set) var tooLate = 0
    private var everyClipIsPublic = true

    public init() {}

    /// Reads `expected.jsonl`. One bad line refuses the whole file: a check
    /// over part of it would look like a check over all of it.
    public static func expected(in data: Data) throws -> [Expected] {
        var lines: [Expected] = []
        var seen: Set<String> = []
        let decoder = JSONDecoder()
        for (index, line) in data.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false).enumerated() {
            if line.allSatisfy({ $0 == UInt8(ascii: " ") || $0 == UInt8(ascii: "\r") || $0 == UInt8(ascii: "\t") }) {
                continue
            }
            guard let one = try? decoder.decode(Expected.self, from: Data(line)),
                  one.used == .plain || (one.cleaned != nil && one.cleanedLikeness != nil) else {
                throw Failure.unreadableLine(index + 1)
            }
            guard seen.insert(one.id).inserted else { throw Failure.sameIDTwice(index + 1) }
            lines.append(one)
        }
        guard !lines.isEmpty else { throw Failure.noLines }
        return lines
    }

    /// Counts one clip. `nil` is a clip that could not be run.
    public mutating func record(_ expected: Expected, _ measured: Measured?) {
        clips += 1
        if !Self.publicClips.contains(expected.id) || expected.clip != "clips/\(expected.id).wav" {
            everyClipIsPublic = false
        }
        guard let measured else {
            notRun.append(expected.id)
            return
        }
        if measured.used != expected.used { usedDiffers.append(expected.id) }
        if Self.trimmed(measured.text) != Self.trimmed(expected.text) { textDiffers.append(expected.id) }
        if !Self.isClose(measured.share, expected.share) { shareDiffers.append(expected.id) }
        // The right answer names the likeness of the cleaned sound only where
        // the clip was cleaned; where it does, both have to be close.
        let cleanedIsClose = expected.cleanedLikeness.map {
            Self.isClose(measured.cleanedLikeness, $0)
        } ?? true
        if !Self.isClose(measured.plainLikeness, expected.plainLikeness) || !cleanedIsClose {
            likenessDiffers.append(expected.id)
        }
        if SecondEar.plainWords(in: measured.text).map(\.letters)
            == SecondEar.plainWords(in: expected.text).map(\.letters) { sameWords += 1 }
        if measured.beganLive { beganLive += 1 }
        if measured.tooLate { tooLate += 1 }
    }

    public var usedAgree: Int { clips - notRun.count - usedDiffers.count }
    public var textAgree: Int { clips - notRun.count - textDiffers.count }
    public var shareAgree: Int { clips - notRun.count - shareDiffers.count }
    public var likenessAgree: Int { clips - notRun.count - likenessDiffers.count }

    public var passed: Bool {
        clips == Self.clipsNeeded
            && usedAgree >= Self.usedNeeded
            && textAgree >= Self.textNeeded
            && shareAgree >= Self.shareNeeded
            && likenessAgree >= Self.likenessNeeded
    }

    /// The report. Never a text or a path. The ids of the clips that differ are
    /// in it only when every clip is one of the 60 public ones; of any other
    /// folder it is numbers only. The last line says passed or not, with the marks.
    public func formatted(includePublicIDs: Bool = false) -> String {
        var lines = [
            "clips: \(clips), not run: \(notRun.count)",
            "same words whatever the punctuation: \(sameWords)",
            "cleaning began while the person spoke: \(beganLive)",
            "out of time after key release: \(tooLate)",
        ]
        if includePublicIDs && everyClipIsPublic && clips == Self.clipsNeeded {
            for (name, ids) in [
                ("not run", notRun), ("used differs", usedDiffers), ("text differs", textDiffers),
                ("share differs", shareDiffers), ("likeness differs", likenessDiffers),
            ] where !ids.isEmpty {
                lines.append("\(name): \(ids.joined(separator: " "))")
            }
        }
        lines.append(
            "\(passed ? "PASSED" : "NOT PASSED"): of \(clips) clips (\(Self.clipsNeeded) needed)"
                + " used \(usedAgree) (\(Self.usedNeeded)), text \(textAgree) (\(Self.textNeeded)),"
                + " share \(shareAgree) (\(Self.shareNeeded)), likeness \(likenessAgree) (\(Self.likenessNeeded))"
        )
        return lines.joined(separator: "\n")
    }

    /// Round each inclusive endpoint to the precision of the measurement.
    /// Widening a Float first could turn a difference of 0.02 into a miss.
    private static func isClose(_ measured: Float?, _ expected: Double) -> Bool {
        guard let measured, measured.isFinite else { return false }
        return measured >= Float(expected - tolerance) && measured <= Float(expected + tolerance)
    }

    private static func isClose(_ measured: Double?, _ expected: Double) -> Bool {
        guard let measured, measured.isFinite else { return false }
        return measured >= (expected - tolerance).nextDown && measured <= (expected + tolerance).nextUp
    }

    private static func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The clips of the check folder: mixed from Common Voice and LibriSpeech
    /// recordings, so their ids are nobody's file names.
    static let publicClips: Set<String> = Set([
        "CR-TalkOver-EN": [0, 6, 7, 10, 19, 22, 72, 76, 81, 84, 88, 89, 103, 107, 118, 126, 142, 146, 155, 156],
        "CR-TalkOver-RU": [2, 9, 39, 55, 58, 59, 63, 65, 66, 76, 98, 117, 129, 132, 135, 138, 143, 148, 153, 156],
        "CR-Cafe-EN": [0, 1, 2, 3, 5],
        "CR-Cafe-RU": [2, 3, 4, 5, 6],
        "H-Quiet-EN": [84, 113, 136, 140, 158],
        "H-Quiet-RU": [7, 41, 65, 71, 102],
    ].flatMap { kind, numbers in
        numbers.map { "\(kind)-\(String(repeating: "0", count: 4 - String($0).count))\($0)" }
    })
}
