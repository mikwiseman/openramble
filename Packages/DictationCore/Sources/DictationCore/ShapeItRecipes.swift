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
        .shorten,
        .post,
    ]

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
            return "Structure this transcript into a concise Markdown specification with `# Summary`, `## Key Points`, and `## Next Steps` in the same language."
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

/// Deterministic 0-ms offline structural shaper that formats transcripts cleanly
/// even on devices or OS versions where Apple Foundation Models is unavailable.
public enum DeterministicRecipeShaper {
    private static let leadingConnectors = [
        "and then ", "also ", "then ", "first, ", "second, ", "third, ", "finally, ",
        "next, ", "plus ", "и потом ", "также ", "ещё ", "еще ", "во-первых, ",
        "во-вторых, ", "в-третьих, ", "потом ",
    ]

    private static let actionCues = [
        "need to", "should", "must", "will ", "let's", "todo", "to-do", "follow up",
        "send ", "fix ", "check ", "ship ", "call ", "email ", "schedule ", "review ",
        "update ", "create ", "build ", "deploy ", "merge ", "test ", "prepare ", "please ",
        "нужно", "надо", "сделать", "отправить", "проверить", "написать", "позвонить",
        "обновить", "исправить", "добавить", "согласовать", "купить", "забрать",
    ]

    public static func shape(_ text: String, recipe: ShapeRecipe) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        switch recipe {
        case .bullets:
            return formatBullets(trimmed)
        case .actionItems:
            return formatActionItems(trimmed)
        case .spec:
            return formatSpec(trimmed)
        case .email:
            return formatEmail(trimmed)
        case .shorten:
            return formatShorten(trimmed)
        case .post:
            return formatPost(trimmed)
        case let .custom(prompt):
            return formatCustom(trimmed, prompt: prompt)
        }
    }

    private static func formatBullets(_ text: String) -> String {
        let items = extractClauses(from: text)
        return items.map { "- \(capitalizeFirst(stripLeadingConnector($0)))" }.joined(separator: "\n")
    }

    private static func formatActionItems(_ text: String) -> String {
        let sentences = splitSentences(text)
        let matched = sentences.filter { sentence in
            let lower = sentence.lowercased()
            return actionCues.contains(where: { lower.contains($0) })
        }
        let source = matched.isEmpty ? extractClauses(from: text) : matched
        return source.map { "- [ ] \(capitalizeFirst(stripLeadingConnector($0)))" }.joined(separator: "\n")
    }

    private static func formatSpec(_ text: String) -> String {
        let sentences = splitSentences(text)
        guard !sentences.isEmpty else { return text }
        let summary = sentences[0]
        let remaining = Array(sentences.dropFirst())

        let actions = remaining.filter { sentence in
            let lower = sentence.lowercased()
            return actionCues.contains(where: { lower.contains($0) })
        }
        let keyPoints = remaining.filter { !actions.contains($0) }

        var sections: [String] = [
            "# Summary",
            "",
            summary,
        ]
        if !keyPoints.isEmpty {
            sections += ["", "## Key Points", ""]
            sections += keyPoints.map { "- \(capitalizeFirst(stripLeadingConnector($0)))" }
        }
        if !actions.isEmpty {
            sections += ["", "## Next Steps", ""]
            sections += actions.map { "- [ ] \(capitalizeFirst(stripLeadingConnector($0)))" }
        } else if keyPoints.isEmpty {
            sections += ["", "## Key Points", "", "- \(summary)"]
        }
        return sections.joined(separator: "\n")
    }

    private static func formatEmail(_ text: String) -> String {
        let russian = isPredominantlyCyrillic(text)
        let lower = text.lowercased()
        let hasGreeting = lower.hasPrefix("hi") || lower.hasPrefix("hello") || lower.hasPrefix("dear ")
            || lower.hasPrefix("привет") || lower.hasPrefix("здравствуй") || lower.hasPrefix("добрый ")
        let hasSignoff = lower.contains("best,") || lower.contains("thanks,") || lower.contains("regards,")
            || lower.contains("спасибо,") || lower.contains("с уважением")

        let sentences = splitSentences(text)
        let body: String
        if sentences.count >= 4 {
            let splitAt = sentences.count / 2
            let firstPara = sentences[..<splitAt].joined(separator: " ")
            let secondPara = sentences[splitAt...].joined(separator: " ")
            body = firstPara + "\n\n" + secondPara
        } else {
            body = text
        }

        var parts: [String] = []
        if !hasGreeting {
            parts.append(russian ? "Привет," : "Hi,")
        }
        parts.append(body)
        if !hasSignoff {
            parts.append(russian ? "Спасибо," : "Best,")
        }
        return parts.joined(separator: "\n\n")
    }

    private static func formatShorten(_ text: String) -> String {
        let sentences = splitSentences(text)
        guard sentences.count > 1 else { return text }
        if sentences.count == 2 {
            return sentences[0]
        }

        // Keep first sentence (anchor) plus top high-signal action/numeric sentences up to ~half count.
        let targetCount = max(1, (sentences.count + 1) / 2)
        var pickedIndices: Set<Int> = [0]
        let scored = sentences.enumerated().dropFirst().map { idx, sentence -> (Int, Int) in
            let lower = sentence.lowercased()
            var score = 0
            if actionCues.contains(where: { lower.contains($0) }) { score += 3 }
            if sentence.contains(where: \.isNumber) { score += 2 }
            if idx == sentences.count - 1 { score += 1 }
            return (idx, score)
        }.sorted { lhs, rhs in
            if lhs.1 != rhs.1 { return lhs.1 > rhs.1 }
            return lhs.0 < rhs.0
        }

        for candidate in scored where pickedIndices.count < targetCount {
            pickedIndices.insert(candidate.0)
        }
        return pickedIndices.sorted().map { sentences[$0] }.joined(separator: " ")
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
            return formatBullets(text)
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
        if lower.contains("short") || lower.contains("concise") || lower.contains("сократ") || lower.contains("короче") {
            return formatShorten(text)
        }
        if lower.contains("post") || lower.contains("пост") {
            return formatPost(text)
        }
        return formatPost(text)
    }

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

    private static func extractClauses(from text: String) -> [String] {
        let sentences = splitSentences(text)
        if sentences.count >= 2 {
            return sentences
        }
        // Single-sentence list separated by commas or semicolons.
        let parts = text
            .split(whereSeparator: { $0 == "," || $0 == ";" })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return parts.count >= 2 ? parts : sentences
    }

    private static func stripLeadingConnector(_ text: String) -> String {
        let lower = text.lowercased()
        for connector in leadingConnectors where lower.hasPrefix(connector) {
            let cut = text.index(text.startIndex, offsetBy: connector.count)
            let rest = String(text[cut...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !rest.isEmpty { return rest }
        }
        return text
    }

    private static func capitalizeFirst(_ text: String) -> String {
        guard let first = text.first else { return text }
        return first.uppercased() + text.dropFirst()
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

/// Coordinates on-device Apple Intelligence shaping with automatic 0-ms
/// deterministic fallback while preserving the untouched `original` layer.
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

        let deterministic = DeterministicRecipeShaper.shape(trimmed, recipe: recipe)
        return base.withShaped(deterministic, recipe: recipe, usedOnDeviceModel: false, at: now)
    }
}
