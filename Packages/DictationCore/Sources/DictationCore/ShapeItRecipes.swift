import Foundation

/// Local structural shaping recipes for Two-Layer Rambles.
public enum ShapeRecipe: Codable, Sendable, Equatable, Hashable {
    case bullets
    case actionItems
    case spec
    case email
    case shorten
    case post
    case custom(prompt: String)

    public static let builtIn: [ShapeRecipe] = [
        .bullets,
        .actionItems,
        .spec,
        .email,
        .post,
        .shorten,
    ]

    /// Rules can arrange a text; only a language model can say it in fewer
    /// words. Without one there is nothing honest to offer here: a rule that
    /// makes a text shorter does it by leaving out what was said.
    public var needsLanguageModel: Bool { self == .shorten }

    /// What to offer on this device, in the order of the menu.
    public static func offered(withLanguageModel available: Bool) -> [ShapeRecipe] {
        builtIn.filter { available || !$0.needsLanguageModel }
    }

    public var recipeID: String {
        switch self {
        case .bullets: return "bullets"
        case .actionItems: return "action_items"
        case .spec: return "spec"
        case .email: return "email"
        case .shorten: return "shorten"
        case .post: return "post"
        case .custom: return "custom"
        }
    }

    public var displayName: String {
        switch self {
        case .bullets: return "Bullet List"
        case .actionItems: return "Action Items"
        case .spec: return "Spec"
        case .email: return "Email"
        case .shorten: return "Shorten"
        case .post: return "Post"
        case .custom: return "Custom"
        }
    }

    /// Instruction passed to `OnDeviceIntelligence` when available.
    public var systemInstruction: String {
        switch self {
        case .bullets:
            return "Turn this transcript into clean, concise Markdown bullet points (`- ...`) in the same language without inventing facts."
        case .actionItems:
            return "Extract concrete action items as Markdown checkboxes (`- [ ] ...`) in the same language. Keep owners and deadlines if mentioned."
        case .spec:
            return "Structure this transcript into a concise Markdown specification: a title, the key points, and the next steps. Write it, headings included, in the language of the transcript."
        case .email:
            return "Format this transcript as a clear, concise, natural email with greeting and sign-off in the same language."
        case .shorten:
            return "Shorten this transcript by roughly half while keeping every concrete fact, decision, and deadline in the same language."
        case .post:
            return "Shape this transcript into a crisp, readable short-paragraph post in the speaker's own voice and language."
        case let .custom(prompt):
            let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty
                ? "Clean up and structure this transcript clearly in the same language."
                : trimmed
        }
    }
}

/// Strict two-layer value model preserving untouched Clean Verbatim (`original`)
/// alongside an optional shaped view (`shaped`).
public struct ShapedRamble: Codable, Sendable, Equatable {
    public let original: String
    public let shaped: String?
    public let recipe: ShapeRecipe?
    public var recipeID: String? { recipe?.recipeID }
    public let shapedAt: Date?
    public let usedOnDeviceModel: Bool

    public init(
        original: String,
        shaped: String? = nil,
        recipe: ShapeRecipe? = nil,
        shapedAt: Date? = nil,
        usedOnDeviceModel: Bool = false
    ) {
        self.original = original
        self.shaped = shaped
        self.recipe = recipe
        self.shapedAt = shapedAt
        self.usedOnDeviceModel = usedOnDeviceModel
    }

    public var activeText: String {
        shaped ?? original
    }

    /// Attaches a newly shaped layer while keeping `original` strictly untouched.
    public func withShaped(
        _ text: String,
        recipe: ShapeRecipe,
        usedOnDeviceModel: Bool,
        at now: Date = Date()
    ) -> ShapedRamble {
        ShapedRamble(
            original: original,
            shaped: text,
            recipe: recipe,
            shapedAt: now,
            usedOnDeviceModel: usedOnDeviceModel
        )
    }

    /// Discards the shaped layer and returns to the untouched verbatim original.
    public func revertingToOriginal() -> ShapedRamble {
        ShapedRamble(
            original: original,
            shaped: nil,
            recipe: nil,
            shapedAt: nil,
            usedOnDeviceModel: false
        )
    }
}

/// Detects sentence-final spoken recipe cues (English & Russian) and strips the
/// cue cleanly without touching ordinary body text or standalone cues.
public enum ShapeSuffixDetector {
    public struct Detection: Sendable, Equatable {
        public let cleanedText: String
        public let recipe: ShapeRecipe?
        public let matchedCue: String?

        public init(cleanedText: String, recipe: ShapeRecipe?, matchedCue: String?) {
            self.cleanedText = cleanedText
            self.recipe = recipe
            self.matchedCue = matchedCue
        }
    }

    /// Ordered longest-first so multi-word phrases win over shorter suffixes.
    private static let cues: [(phrase: String, recipe: ShapeRecipe)] = [
        ("as a bullet list", .bullets),
        ("as bullet points", .bullets),
        ("in bullet points", .bullets),
        ("make it bullets", .bullets),
        ("as bullets", .bullets),
        ("в виде списка задач", .actionItems),
        ("списком задач", .actionItems),
        ("в виде списка", .bullets),
        ("как список", .bullets),
        ("списком", .bullets),

        ("as a to-do list", .actionItems),
        ("as a todo list", .actionItems),
        ("as action items", .actionItems),
        ("as tasks", .actionItems),
        ("в виде задач", .actionItems),
        ("как задачи", .actionItems),

        ("as a short email", .email),
        ("as an email", .email),
        ("as a mail", .email),
        ("в виде письма", .email),
        ("как письмо", .email),

        ("as a specification", .spec),
        ("as a spec", .spec),
        ("as a brief", .spec),
        ("как спецификацию", .spec),
        ("как спеку", .spec),
        ("как тз", .spec),

        ("make it shorter", .shorten),
        ("keep it short", .shorten),
        ("shorten it", .shorten),
        ("сократи", .shorten),
        ("короче", .shorten),

        ("as a channel post", .post),
        ("as a post", .post),
        ("в виде поста", .post),
        ("как пост", .post),
    ]

    public static func detect(in text: String) -> Detection {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return Detection(cleanedText: trimmed, recipe: nil, matchedCue: nil)
        }

        let trailingPunct = CharacterSet(charactersIn: ".!?,;: ")
        let normalizedTail = trimmed.lowercased().trimmingCharacters(in: trailingPunct)

        for entry in cues where normalizedTail.hasSuffix(entry.phrase) {
            let cutoff = normalizedTail.index(normalizedTail.endIndex, offsetBy: -entry.phrase.count)
            if cutoff > normalizedTail.startIndex {
                let preceding = normalizedTail[normalizedTail.index(before: cutoff)]
                guard preceding.unicodeScalars.last?.properties.isWhitespace == true
                    || preceding == "," || preceding == "—" || preceding == "-" else {
                    continue
                }
            }

            guard let range = trimmed.range(of: entry.phrase, options: [.backwards, .caseInsensitive]) else {
                continue
            }
            let prefix = String(trimmed[..<range.lowerBound])
                .trimmingCharacters(in: CharacterSet(charactersIn: " ,;:-—\n\t"))

            // Standalone cue without body content is kept as ordinary text.
            guard !prefix.isEmpty else {
                return Detection(cleanedText: trimmed, recipe: nil, matchedCue: nil)
            }
            return Detection(cleanedText: prefix, recipe: entry.recipe, matchedCue: entry.phrase)
        }

        return Detection(cleanedText: trimmed, recipe: nil, matchedCue: nil)
    }
}

/// Arranges a text by rules alone, for devices without a language model.
///
/// It moves sentences and marks them; it never rewrites one, and it drops one
/// only for tasks, where picking them out is the point. It writes no headings
/// of its own, so what comes out is in the language that was spoken.
public enum DeterministicRecipeShaper {
    private static let leadingConnectors = [
        "and then ", "and ", "also, ", "also ", "then ", "first, ", "second, ", "third, ", "finally, ",
        "next, ", "plus ", "и потом ", "а также ", "также ", "во-первых, ", "во-вторых, ",
        "в-третьих, ", "потом ", "и ",
    ]

    /// "Also" only before what is to be done, as in "ещё купи молоко".
    /// Elsewhere it says how often, how many or not yet, and there it stays:
    /// "ещё раз", "ещё три письма", "ещё не готово".
    private static let connectorsBeforeAVerb = ["ещё ", "еще "]

    /// Say that something is to be done, wherever they stand in a sentence.
    private static let duties = [
        "need to", "needs to", "have to", "should", "must", "let's", "todo", "to-do", "follow up",
        "i will", "we will", "i'll", "we'll", "please",
        "нужно", "нужен", "нужна", "нужны", "надо", "должен", "должна", "должны", "давай", "давайте",
        "не забыть", "пожалуйста",
    ]

    /// Say it only where a sentence, or a new part of one, begins: "check the
    /// tests" is a task, "the check came back clean" is not.
    private static let openingVerbs = [
        "send", "fix", "check", "ship", "call", "email", "write", "schedule", "review", "update",
        "create", "add", "build", "deploy", "merge", "test", "prepare", "verify", "buy", "book", "ask",
        "сделать", "отправить", "проверить", "написать", "позвонить", "обновить", "исправить",
        "добавить", "согласовать", "купить", "забрать", "заказать", "спросить", "подготовить",
        "сделай", "отправь", "проверь", "напиши", "позвони", "обнови", "исправь", "добавь",
        "согласуй", "купи", "забери", "закажи", "спроси", "подготовь",
    ]

    /// Where one sentence can start a second task.
    private static let joints = [", and then ", ", and ", ", then ", " and then ", " and ", ", а потом ", ", и ", " и ", "; ", ", "]

    public static func shape(_ text: String, recipe: ShapeRecipe) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        switch recipe {
        case .bullets:
            return items(from: trimmed).map { "- \(asItem($0))" }.joined(separator: "\n")
        case .actionItems:
            return formatActionItems(trimmed)
        case .spec:
            return formatSpec(trimmed)
        case .email:
            return formatEmail(trimmed)
        case .post:
            return formatPost(trimmed)
        case .shorten:
            return trimmed
        case let .custom(prompt):
            return formatCustom(trimmed, prompt: prompt)
        }
    }

    private static func formatActionItems(_ text: String) -> String {
        let tasks = splitSentences(text).flatMap(tasks(in:))
        let source = tasks.isEmpty ? items(from: text) : tasks
        return source.map { "- [ ] \(asItem($0))" }.joined(separator: "\n")
    }

    private static func formatSpec(_ text: String) -> String {
        let sentences = splitSentences(text)
        guard let subject = sentences.first else { return text }
        var points: [String] = []
        var steps: [String] = []
        for sentence in sentences.dropFirst() {
            let found = tasks(in: sentence)
            if found.isEmpty { points.append(sentence) } else { steps += found }
        }
        var sections = [subject.count <= 80 ? "# \(withoutFullStop(subject))" : subject]
        if !points.isEmpty { sections.append(points.map { "- \(asItem($0))" }.joined(separator: "\n")) }
        if !steps.isEmpty { sections.append(steps.map { "- [ ] \(asItem($0))" }.joined(separator: "\n")) }
        return sections.joined(separator: "\n\n")
    }

    private static func formatEmail(_ text: String) -> String {
        let lower = text.lowercased()
        let sentences = splitSentences(text)
        let body: String
        if sentences.count >= 4 {
            let middle = sentences.count / 2
            body = sentences[..<middle].joined(separator: " ") + "\n\n" + sentences[middle...].joined(separator: " ")
        } else {
            body = text
        }

        // A greeting in a language that was not spoken is worse than none.
        let polite: (greeting: String, signOff: String)?
        if isPredominantlyCyrillic(text) {
            polite = CyrillicLanguage.isNotRussian(text) ? nil : ("Привет,", "Спасибо,")
        } else {
            polite = looksEnglish(lower) ? ("Hi,", "Best,") : nil
        }
        let greets = ["hi", "hey", "hello", "dear", "привет", "здравствуй", "здравствуйте", "добрый", "доброе"]
            .contains { starts(lower, with: $0) }
        let signsOff = ["best,", "thanks,", "regards,", "спасибо,", "с уважением"].contains { lower.contains($0) }

        var parts: [String] = []
        if let polite, !greets { parts.append(polite.greeting) }
        parts.append(body)
        if let polite, !signsOff { parts.append(polite.signOff) }
        return parts.joined(separator: "\n\n")
    }

    private static func formatPost(_ text: String) -> String {
        let sentences = splitSentences(text)
        guard sentences.count > 1 else { return text }
        var paragraphs: [String] = [sentences[0]]
        var current: [String] = []
        for sentence in sentences.dropFirst() {
            current.append(sentence)
            if current.count >= 2 {
                paragraphs.append(current.joined(separator: " "))
                current.removeAll()
            }
        }
        if !current.isEmpty {
            paragraphs.append(current.joined(separator: " "))
        }
        return paragraphs.joined(separator: "\n\n")
    }

    private static func formatCustom(_ text: String, prompt: String) -> String {
        let lower = prompt.lowercased()
        if lower.contains("bullet") || lower.contains("список") {
            return shape(text, recipe: .bullets)
        }
        if lower.contains("action") || lower.contains("task") || lower.contains("todo") || lower.contains("задач") {
            return formatActionItems(text)
        }
        if lower.contains("email") || lower.contains("mail") || lower.contains("письм") {
            return formatEmail(text)
        }
        if lower.contains("spec") || lower.contains("спеку") || lower.contains("тз") {
            return formatSpec(text)
        }
        return formatPost(text)
    }

    // MARK: - Tasks

    /// The tasks in a sentence, each on its own, or none.
    private static func tasks(in sentence: String) -> [String] {
        guard isTask(sentence) else { return [] }
        var found: [String] = []
        var rest = Substring(sentence)
        var searchFrom = rest.startIndex
        while searchFrom < rest.endIndex {
            guard let joint = joints.first(where: { rest[searchFrom...].hasPrefix($0) }) else {
                searchFrom = rest.index(after: searchFrom)
                continue
            }
            let after = rest.index(searchFrom, offsetBy: joint.count)
            if searchFrom > rest.startIndex, opensWithVerb(rest[after...].lowercased()) {
                found.append(String(rest[..<searchFrom]))
                rest = rest[after...]
                searchFrom = rest.startIndex
            } else {
                searchFrom = after
            }
        }
        return found + [String(rest)]
    }

    private static func isTask(_ sentence: String) -> Bool {
        let lower = sentence.lowercased().replacingOccurrences(of: "’", with: "'")
        return opensWithVerb(stripLeadingConnector(lower)) || duties.contains { containsWords($0, in: lower) }
    }

    private static func opensWithVerb(_ lower: String) -> Bool {
        openingVerbs.contains { starts(lower, with: $0) }
    }

    private static func starts(_ text: String, with words: String) -> Bool {
        text.hasPrefix(words) && !isWordCharacter(text.dropFirst(words.count).first)
    }

    /// Whole words only: "надо" is not in "надолго", nor "test" in "latest".
    private static func containsWords(_ words: String, in text: String) -> Bool {
        var from = text.startIndex
        while let found = text.range(of: words, range: from..<text.endIndex) {
            let before = found.lowerBound > text.startIndex ? text[text.index(before: found.lowerBound)] : nil
            let after = found.upperBound < text.endIndex ? text[found.upperBound] : nil
            if !isWordCharacter(before), !isWordCharacter(after) { return true }
            from = found.upperBound
        }
        return false
    }

    private static func isWordCharacter(_ character: Character?) -> Bool {
        character.map { $0.isLetter || $0.isNumber } ?? false
    }

    // MARK: - Sentences

    private static func splitSentences(_ text: String) -> [String] {
        let chars = Array(text)
        var sentences: [String] = []
        var current = ""
        for idx in chars.indices {
            let ch = chars[idx]
            if ch == "\n" {
                let piece = current.trimmingCharacters(in: .whitespacesAndNewlines)
                if !piece.isEmpty { sentences.append(piece) }
                current = ""
                continue
            }
            current.append(ch)
            if ch == "." || ch == "!" || ch == "?" {
                let isBoundary = (idx + 1 == chars.count) || chars[idx + 1].isWhitespace
                if isBoundary {
                    let piece = current.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !piece.isEmpty { sentences.append(piece) }
                    current = ""
                }
            }
        }
        let remainder = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !remainder.isEmpty {
            sentences.append(remainder)
        }
        return sentences
    }

    /// Sentences, or what one sentence lists. Two parts are not a list:
    /// "however, I agree" is one thought.
    private static func items(from text: String) -> [String] {
        let sentences = splitSentences(text)
        guard sentences.count == 1 else { return sentences }
        let parts = text
            .split(whereSeparator: { $0 == "," || $0 == ";" })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return parts.count >= 3 ? parts : sentences
    }

    /// As a line of a list: no "and then" before it and no full stop after.
    private static func asItem(_ text: String) -> String {
        let item = withoutFullStop(stripLeadingConnector(text))
        guard let first = item.first else { return item }
        return first.uppercased() + item.dropFirst()
    }

    private static func withoutFullStop(_ text: String) -> String {
        text.hasSuffix(".") && !text.hasSuffix("..") ? String(text.dropLast()) : text
    }

    private static func stripLeadingConnector(_ text: String) -> String {
        let lower = text.lowercased()
        func after(_ connector: String) -> String? {
            guard lower.hasPrefix(connector) else { return nil }
            let cut = text.index(text.startIndex, offsetBy: connector.count)
            let rest = String(text[cut...]).trimmingCharacters(in: .whitespacesAndNewlines)
            return rest.isEmpty ? nil : rest
        }
        if let rest = leadingConnectors.lazy.compactMap(after).first { return rest }
        if let rest = connectorsBeforeAVerb.lazy.compactMap(after).first, opensWithVerb(rest.lowercased()) {
            return rest
        }
        return text
    }

    // MARK: - Languages

    /// By its small words; a text with none of them passes when nothing in it
    /// is spelled as English is not.
    private static func looksEnglish(_ lower: String) -> Bool {
        ["the", "and", "you", "your", "this", "with", "that", "please", "are", "thanks"]
            .contains { containsWords($0, in: lower) } || !lower.contains { $0.isLetter && !$0.isASCII }
    }

    private static func isPredominantlyCyrillic(_ text: String) -> Bool {
        var cyrillic = 0
        var latin = 0
        for scalar in text.unicodeScalars {
            if (0x0400...0x04FF).contains(scalar.value) {
                cyrillic += 1
            } else if (0x0041...0x005A).contains(scalar.value) || (0x0061...0x007A).contains(scalar.value) {
                latin += 1
            }
        }
        return cyrillic > latin
    }
}

/// Shapes with the language model on the device, or by rules without one, and
/// always keeps the untouched `original` layer.
public enum RambleShaper {
    public static func buildPrompt(for text: String, recipe: ShapeRecipe) -> String {
        """
        Instruction:
        \(recipe.systemInstruction)

        Transcript:
        \(text.trimmingCharacters(in: .whitespacesAndNewlines))
        """
    }

    public static func shape(
        _ original: String,
        recipe: ShapeRecipe,
        intelligence: (any OnDeviceIntelligenceServicing)? = nil,
        now: Date = Date()
    ) async -> ShapedRamble {
        let base = ShapedRamble(original: original)
        let trimmed = original.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return base }

        if let intelligence, intelligence.isAvailable {
            do {
                let revised = try await intelligence.rewrite(
                    text: trimmed,
                    instruction: recipe.systemInstruction
                )
                let clean = revised.trimmingCharacters(in: .whitespacesAndNewlines)
                if !clean.isEmpty {
                    return base.withShaped(clean, recipe: recipe, usedOnDeviceModel: true, at: now)
                }
            } catch {
                // Fall back deterministically offline so Shape It never blocks or fails silently.
            }
        }

        // Better the text as it was than one with sentences missing.
        guard !recipe.needsLanguageModel else { return base }
        let deterministic = DeterministicRecipeShaper.shape(trimmed, recipe: recipe)
        return base.withShaped(deterministic, recipe: recipe, usedOnDeviceModel: false, at: now)
    }
}
