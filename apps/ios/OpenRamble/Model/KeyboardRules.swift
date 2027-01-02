import DictationCore
import Foundation
import LocalASR

// The rules the dictation keyboard works by. Pure: presses, amounts of memory
// and audio go in, and what to do comes out. Compiled into the keyboard, and
// into the app so its tests can hold them to their word.

/// What a press of the red block means.
///
/// Hold it and speak: your words land when you let go, as on the Mac. Press
/// it and let go at once: it listens until you press it again.
struct PressRule: Equatable, Sendable {
    /// A press shorter than this is a tap.
    static let hold: Duration = .milliseconds(400)

    enum Standing: Equatable, Sendable {
        /// Nothing is being heard.
        case idle
        /// A take is being heard, or is about to be.
        case listening
        /// The last take's words are on their way.
        case writing
    }

    enum Order: Equatable, Sendable {
        case start
        case finish
    }

    /// When the press that started the take went down, until it is let go.
    private var startedAt: ContinuousClock.Instant?

    /// The block went down.
    mutating func down(while standing: Standing, at now: ContinuousClock.Instant) -> Order? {
        switch standing {
        case .idle:
            startedAt = now
            return .start
        case .listening:
            startedAt = nil
            return .finish
        case .writing:
            return nil
        }
    }

    /// The finger left the block.
    mutating func up(at now: ContinuousClock.Instant) -> Order? {
        guard let startedAt else { return nil }
        self.startedAt = nil
        return startedAt.duration(to: now) >= Self.hold ? .finish : nil
    }
}

/// Keep only the two spacing decisions for a take, never the field's words.
/// Before and after are in document order, including for Hebrew.
struct Spacing {
    private let leading: Bool
    private let trailing: Bool

    init(before: String?, after: Character?) {
        let left = before?.last
        let rightWord = after.map(Self.word) == true
        // Between two word characters assume an edit within one word.
        // Also leave joins in links, paths and identifiers alone.
        let connectors = "/\\@_-"
        // A sign in a link can also end a take in prose, as in 45% or C++.
        let signs = "#=+&%~"
        // A dot or sign inside an address can look like the end of a take.
        let inAddress = (after == "." || after == "?" || after == ":" || left.map(signs.contains) == true)
            && before.map(Self.addressToken) == true
        let withinToken = inAddress || (rightWord && (left.map(Self.word) == true || left == "." || left == ":" || left == "?"))
            || left.map { connectors.contains($0) || (rightWord && signs.contains($0)) } == true
            || after.map { connectors.contains($0) || signs.contains($0) } == true
        guard before != nil, !withinToken,
              left.map(Self.unspaced) != true, after.map(Self.unspaced) != true else {
            leading = false
            trailing = false
            return
        }

        // Nordic and reversed guillemets can open on the same side as
        // another language's closing mark.
        var opener = left.map { "([{<«‹„‚“‘\"'¿¡״׳".contains($0) } == true
            || (rightWord && left.map { "»›”’".contains($0) } == true)
            || (left == "»" && after == "«") || (left == "›" && after == "‹")
            || (left == "”" && after == "”") || (left == "’" && after == "’")
            || left?.unicodeScalars.first?.properties.generalCategory == .openPunctuation
        // A shared opening/closing mark after a word or stop closes it.
        // Leave an apostrophe within a word attached.
        if let left, "\"'“‘”’«‹»›״׳".contains(left), let prior = before?.dropLast().last {
            opener = prior.isWhitespace || ":—–<«‹„‚“‘¿¡".contains(prior)
                || prior.unicodeScalars.first?.properties.generalCategory == .openPunctuation
                || (rightWord && "'’".contains(left))
            // French spaces inside « … » can look like the start of Danish »…«.
            if left == "»", prior.isWhitespace, before?.first(where: { "«»".contains($0) }) == "«" {
                opener = false
            }
        }
        leading = left?.isWhitespace == false && !opener
        trailing = rightWord
    }

    func joined(_ words: String) -> String {
        guard let first = words.first, let last = words.last else { return words }
        let prefix = leading && !first.isWhitespace && !",.;:!?…%)]}»›”’".contains(first)
            && words.first(where: Self.word).map(Self.unspaced) != true
        let suffix = trailing && Self.spacedEnding(words, last)
        return (prefix ? " " : "") + words + (suffix ? " " : "")
    }

    private static func addressToken(_ text: String) -> Bool {
        text.reversed().prefix(while: { !$0.isWhitespace }).contains { "/\\@".contains($0) }
    }

    private static func spacedEnding(_ words: String, _ last: Character) -> Bool {
        // Keep a mail tag (name+) or a dialling prefix (+) attached.
        if last == "+" && !words.hasSuffix("++") { return false }
        let sign = (last.isSymbol && last != "<") || "%#&".contains(last) || last.unicodeScalars.last?.value == 0x20E3
        if sign && addressToken(words) { return false }
        guard sign || word(last) || ".,;:!?…)]}»›”’\"'“«".contains(last) else { return false }
        guard let edge = words.last(where: word) else { return sign }
        return !unspaced(edge)
    }

    static func joined(after before: String?, words: String) -> String {
        Spacing(before: before, after: nil).joined(words)
    }

    private static func word(_ c: Character) -> Bool { c.isLetter || c.isNumber }

    private static func unspaced(_ c: Character) -> Bool {
        switch c.unicodeScalars.first!.value {
        case 0x0E00...0x0E7F, 0x3000...0x30FF, 0x31F0...0x31FF, 0x3400...0x9FFF,
             0xF900...0xFAFF, 0xFF61...0xFF9F, 0x20000...0x323AF: true
        default: false
        }
    }
}

/// A take on its chip: the start of its words, on one line.
enum ChipLine {
    private static let longest = 34

    /// Reads no further than the chip shows, however long the take is.
    static func of(_ text: some Sequence<Character>) -> String {
        var line = ""
        var space = false
        for character in text {
            guard !character.isWhitespace else {
                space = !line.isEmpty
                continue
            }
            if space { line.append(" ") }
            space = false
            line.append(character)
            if line.count > longest { return String(line.prefix(longest - 1)) + "…" }
        }
        return line
    }
}

/// The person's own words while the keyboard is up: read from their file once,
/// when a take or the engine first needs them, and then only put in the style
/// that is chosen.
struct VisitWords {
    private var style = ToneProfile.prose
    private var read: Polish?

    /// The keyboard came up. The app may have saved other words since.
    mutating func arrive() { read = nil }

    mutating func choose(_ style: ToneProfile) {
        guard style != self.style else { return }
        self.style = style
        read = read.map { Polish(replacements: $0.replacements, snippets: $0.snippets, toneProfile: style) }
    }

    mutating func polish(from file: () -> Data?) -> Polish {
        if let read { return read }
        let book = file().flatMap { try? DictionaryTransfer.readBundle($0) }
        let polish = Polish(replacements: book?.replacements ?? [], snippets: book?.snippets ?? [], toneProfile: style)
        read = polish
        return polish
    }
}

/// The field the cursor is in, as the system names it.
///
/// The system's header promises a name for every field, yet hands over none
/// while the keyboard loads or a field goes away. Swift's own
/// `documentIdentifier` stops the keyboard there, so the name is asked for in
/// a way that takes no for an answer.
enum TypingField {
    static func name(of proxy: any NSObjectProtocol) -> UUID? {
        let name = NSSelectorFromString("documentIdentifier")
        guard proxy.responds(to: name) else { return nil }
        return proxy.perform(name)?.takeUnretainedValue() as? UUID
    }
}

/// The words the keyboard last put at the cursor, which the undo key takes back.
///
/// It takes them back only while they still stand right before the cursor, in
/// the field they went into. After anything else was typed, or the cursor or
/// the field changed, the same presses would delete other words.
struct Insertion: Equatable, Sendable {
    let text: String
    /// The field the words went into, as the system names it.
    let field: UUID

    /// `before` is what the field says stands before the cursor. A field may
    /// say only the end of it, and says nothing when it is empty.
    func stands(in field: UUID, before: String?) -> Bool {
        guard field == self.field, let before, !before.isEmpty else { return false }
        let shared = min(before.count, text.count)
        return before.suffix(shared) == text.suffix(shared)
    }
}

/// A press always stays in the host field. Speaker verification needs a second
/// model, so never substitute an unfiltered take without a separate choice.
enum KeyboardStart {
    case needsAccess, needsModel, confirmWithoutLock, inPlace

    /// `locked` is what the app wrote down for the keyboard, and nil where it wrote nothing that
    /// can be read. Then nobody knows, and the keyboard asks as if "Only me" were on.
    init(fullAccess: Bool, model: Bool, locked: Bool?) {
        if !fullAccess { self = .needsAccess }
        else if !model { self = .needsModel }
        else if locked != false { self = .confirmWithoutLock }
        else { self = .inPlace }
    }
}

/// Whether the engine fits in what the system still allows the keyboard.
///
/// The system ends a keyboard the moment it holds more memory than its
/// allowance, in the middle of a word. So the keyboard asks first. The engine
/// was measured on its CPU kernels with two threads and the shipping model:
/// 33 MB with the model open, 43 MB while it recognizes eight seconds, 76 MB
/// at twenty, 110 MB at thirty. The keyboard never hands it more than twenty
/// seconds (`Stretches`), and keeps a reserve for everything that is not the
/// engine. Under pressure use the smaller measured window with the same reserve.
enum KeyboardMemory {
    static let megabyte = 1_048_576
    /// The engine at its fullest here: the model open and twenty seconds in hand.
    static let engine = 76 * megabyte
    /// The audio waiting to be written, the page, and room for error.
    static let reserve = 16 * megabyte
    static let needed = engine + reserve

    /// The model open on its own, before it is handed audio.
    static let model = 33 * megabyte

    static func maxSeconds(headroom: Int, modelOpen: Bool = false) -> Int? {
        if headroom == 0 { return Stretches.longest }
        let effective = modelOpen ? headroom + model : headroom
        if fits(headroom: effective) { return Stretches.longest }
        return effective >= 43 * megabyte + reserve ? 8 : nil
    }

    /// `headroom` is what `os_proc_available_memory()` says before the model
    /// is opened. It says zero where the system keeps no such count, which is
    /// the Simulator.
    static func fits(headroom: Int) -> Bool {
        headroom == 0 || headroom >= needed
    }
}

/// Battery-safe idle session lifecycle & low-memory scratch-trim (`ore_session_trim`)
/// policy for the iOS Dictation Keyboard so follow-up takes stay instant inside
/// host apps without exceeding memory limits or draining battery.
enum KeyboardSessionPolicy {
    enum Decision: Equatable, Sendable {
        case stayWarm
        case trimScratch
        case sleepEngine
    }

    static let idleTrimAfter: TimeInterval = 45
    static let idleSleepAfter: TimeInterval = 180
    static let lowMemoryTrimHeadroomBytes = 88 * KeyboardMemory.megabyte

    static func decision(
        idleSeconds: TimeInterval,
        headroomBytes: Int,
        isModelOpen: Bool
    ) -> Decision {
        guard isModelOpen else { return .stayWarm }
        if idleSeconds >= idleSleepAfter {
            return .sleepEngine
        }
        if headroomBytes > 0 && headroomBytes < lowMemoryTrimHeadroomBytes {
            return .trimScratch
        }
        if idleSeconds >= idleTrimAfter {
            return .trimScratch
        }
        return .stayWarm
    }
}

/// Hands the engine a take's audio in stretches it has room for.
///
/// Memory grows with the length of what the engine is given at once, so in
/// the keyboard nothing longer than twenty seconds reaches it. Longer audio
/// is cut where a file is cut (`FilePiecePlanner`): at its quietest moments,
/// silence left out, the piece length the Mac and the server already use for
/// anything over half a minute.
enum Stretches {
    /// The longest stretch, in seconds.
    static let longest = FilePiecePlanner.defaultSeconds

    static func hear(
        _ samples: [Float],
        maxSeconds: Int = longest,
        hasSpeechAfter: EmptyPiece.Detector? = nil,
        shouldYield: @escaping @Sendable () -> Bool,
        with listen: LiveWriting.Listen
    ) async throws -> ASRResult {
        let rate = FilePiecePlanner.sampleRate
        guard samples.count > maxSeconds * rate else {
            return try await listen(samples, shouldYield)
        }
        var texts: [String] = []
        var words: [ASRResult.Word] = []
        var processing = 0.0
        var previous: EmptyPiece.Previous?
        for piece in FilePiecePlanner.pieces(of: samples, atMost: maxSeconds) {
            let cut = RecognitionCut.piece(before: piece.lowerBound > 0, after: piece.upperBound < samples.count)
            let audio = Array(samples[piece])
            let first = try await RecognitionCut.$current.withValue(cut) {
                try await listen(audio, shouldYield)
            }
            let heard = try await EmptyPiece.checked(
                first, samples: audio, at: piece.lowerBound, after: cut.after, previous: previous,
                limit: maxSeconds * rate, hasSpeechAfter: hasSpeechAfter
            ) { try await listen($0, shouldYield) }
            previous = EmptyPiece.Previous(audio, heard)
            let shift = Double(piece.lowerBound) / Double(rate)
            let text = heard.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { texts.append(text) }
            words += heard.words.map {
                ASRResult.Word(text: $0.text, start: $0.start + shift, end: $0.end + shift, confidence: $0.confidence)
            }
            processing += heard.processingDuration
        }
        return ASRResult(
            text: texts.joined(separator: " "),
            words: words,
            audioDuration: Double(samples.count) / Double(rate),
            processingDuration: processing
        )
    }
}
