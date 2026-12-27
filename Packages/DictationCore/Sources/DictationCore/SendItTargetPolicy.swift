import Foundation

/// Keystroke used to submit a prompt or message after an explicit sentence-final
/// `"Send it."` / `"Press enter."` / `"Отправь."` command.
public enum SendItSubmitKey: String, Codable, Sendable, Equatable, CaseIterable {
    case returnKey
    case commandReturn
}

/// Per-application opt-in entry in the Send It Everywhere catalog.
public struct SendItAppRule: Codable, Sendable, Equatable, Identifiable {
    public var id: String { bundleIdentifier }
    public let bundleIdentifier: String
    public let displayName: String
    public var isEnabled: Bool
    public var submitKey: SendItSubmitKey

    public init(
        bundleIdentifier: String,
        displayName: String,
        isEnabled: Bool,
        submitKey: SendItSubmitKey = .returnKey
    ) {
        self.bundleIdentifier = bundleIdentifier.lowercased()
        self.displayName = displayName
        self.isEnabled = isEnabled
        self.submitKey = submitKey
    }
}

/// Pure evaluation outcome for a potential sentence-final Send It command.
public struct SendItDecision: Sendable, Equatable {
    public let strippedText: String
    public let shouldSubmit: Bool
    public let submitKey: SendItSubmitKey?
    public let matchedPhrase: String?

    public init(
        strippedText: String,
        shouldSubmit: Bool,
        submitKey: SendItSubmitKey?,
        matchedPhrase: String?
    ) {
        self.strippedText = strippedText
        self.shouldSubmit = shouldSubmit
        self.submitKey = submitKey
        self.matchedPhrase = matchedPhrase
    }
}

/// Per-app opt-in policy extending explicit sentence-final `"Send it."`,
/// `"Press enter."`, and `"Отправь."` beyond Terminals to AI chats, IDEs, and
/// messengers while strictly refusing mid-sentence occurrences.
public struct SendItTargetPolicy: Codable, Sendable, Equatable {
    public static let defaultOptInAppCatalog: [SendItAppRule] = [
        SendItAppRule(bundleIdentifier: "com.anthropic.claudefordesktop", displayName: "Claude", isEnabled: false),
        SendItAppRule(bundleIdentifier: "com.openai.chat", displayName: "ChatGPT", isEnabled: false),
        SendItAppRule(bundleIdentifier: "com.todesktop.230313mzl4w4u92", displayName: "Cursor", isEnabled: false),
        SendItAppRule(bundleIdentifier: "com.microsoft.vscode", displayName: "Visual Studio Code", isEnabled: false),
        SendItAppRule(bundleIdentifier: "com.microsoft.vscodeinsiders", displayName: "VS Code Insiders", isEnabled: false),
        SendItAppRule(bundleIdentifier: "com.tinyspeck.slackmacgap", displayName: "Slack", isEnabled: false),
        SendItAppRule(bundleIdentifier: "ru.keepcoder.telegram", displayName: "Telegram", isEnabled: false),
        SendItAppRule(bundleIdentifier: "org.telegram.desktop", displayName: "Telegram Desktop", isEnabled: false),
    ]

    /// Apps that are in the catalog under another bundle identifier. Telegram
    /// Desktop from telegram.org is the same app as the one from the App Store.
    private static let sameApp = ["com.tdesktop.telegram": "org.telegram.desktop"]

    public var enabledBundleIdentifiers: Set<String>
    public var customSubmitKeys: [String: SendItSubmitKey]
    public var allowAllTerminals: Bool

    public init(
        enabledBundleIdentifiers: Set<String> = [],
        customSubmitKeys: [String: SendItSubmitKey] = [:],
        allowAllTerminals: Bool = true
    ) {
        self.enabledBundleIdentifiers = Set(enabledBundleIdentifiers.map { $0.lowercased() })
        self.customSubmitKeys = Dictionary(
            uniqueKeysWithValues: customSubmitKeys.map { ($0.key.lowercased(), $0.value) }
        )
        self.allowAllTerminals = allowAllTerminals
    }

    public mutating func setEnabled(_ enabled: Bool, forBundleIdentifier bundleIdentifier: String) {
        let key = bundleIdentifier.lowercased()
        if enabled {
            enabledBundleIdentifiers.insert(key)
        } else {
            enabledBundleIdentifiers.remove(key)
        }
    }

    public func isEnabled(for target: TargetApplication?) -> Bool {
        guard let target else { return false }
        if Self.identifiers(of: target).contains(where: enabledBundleIdentifiers.contains) {
            return true
        }
        if allowAllTerminals, PromptModePolicy.category(for: target) == .terminal {
            return true
        }
        return false
    }

    public func submitKey(for target: TargetApplication?) -> SendItSubmitKey {
        Self.identifiers(of: target).lazy.compactMap { customSubmitKeys[$0] }.first ?? .returnKey
    }

    /// The app's own identifier, then the one the catalog has it under.
    private static func identifiers(of target: TargetApplication?) -> [String] {
        guard let own = target?.bundleIdentifier?.lowercased() else { return [] }
        return [own] + [sameApp[own]].compactMap { $0 }
    }

    /// Evaluates whether `text` closes with an explicit sentence-final Send It
    /// command for an enabled `target`.
    ///
    /// Safety invariants:
    /// - Never submits when `target` is not enabled.
    /// - Never submits on mid-sentence or mid-clause occurrences (the preceding
    ///   body MUST close with terminal sentence punctuation `.`, `!`, `?`, or `…`).
    /// - Never submits when the command is spoken alone.
    public func evaluate(text: String, target: TargetApplication?) -> SendItDecision {
        guard isEnabled(for: target), !TextPipeline.requestsLiteralDraft(text) else {
            return SendItDecision(strippedText: text, shouldSubmit: false, submitKey: nil, matchedPhrase: nil)
        }

        let parsed = TrailingCommandParser.parse(text)
        guard parsed.command == .pressReturn,
              !parsed.text.isEmpty,
              Self.endsSentence(parsed.text) else {
            return SendItDecision(strippedText: text, shouldSubmit: false, submitKey: nil, matchedPhrase: nil)
        }

        let matched = Self.matchedReturnPhrase(in: text)
        return SendItDecision(
            strippedText: parsed.text,
            shouldSubmit: true,
            submitKey: submitKey(for: target),
            matchedPhrase: matched
        )
    }

    private static func endsSentence(_ text: String) -> Bool {
        guard let last = text.trimmingCharacters(in: .whitespacesAndNewlines).last else {
            return false
        }
        return CleanVerbatim.sentenceEnding.contains(last)
    }

    private static func matchedReturnPhrase(in text: String) -> String? {
        let tail = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .trimmingCharacters(in: CharacterSet(charactersIn: ".!?,;: "))
        return TrailingCommand.pressReturn.phrases.first(where: { tail.hasSuffix($0) })
    }
}
