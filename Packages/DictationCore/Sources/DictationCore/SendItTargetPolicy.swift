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
        if let bundle = target.bundleIdentifier?.lowercased(),
           enabledBundleIdentifiers.contains(bundle) {
            return true
        }
        if allowAllTerminals, PromptModePolicy.category(for: target) == .terminal {
            return true
        }
        return false
    }

    /// Convenience alias matching `TextPipeline(allowPressReturnCommand:)`.
    public func allowsPressReturn(for target: TargetApplication?) -> Bool {
        isEnabled(for: target)
    }

    public func submitKey(for target: TargetApplication?) -> SendItSubmitKey {
        if let bundle = target?.bundleIdentifier?.lowercased(),
           let custom = customSubmitKeys[bundle] {
            return custom
        }
        return .returnKey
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
        guard isEnabled(for: target) else {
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

/// User-pinned background destination application for routing rambles even while
/// looking at another window (e.g. pinning Claude Desktop while reading docs).
public struct PinnedTargetApp: Codable, Sendable, Equatable {
    public let bundleIdentifier: String
    public let displayName: String
    public let processIdentifier: Int32?
    public let pinnedAt: Date
    public let expiresAt: Date?

    public init(
        bundleIdentifier: String,
        displayName: String,
        processIdentifier: Int32? = nil,
        pinnedAt: Date = Date(),
        expiresAt: Date? = nil
    ) {
        // As macOS writes it: whoever pastes compares it letter for letter.
        self.bundleIdentifier = bundleIdentifier
        self.displayName = displayName
        self.processIdentifier = processIdentifier
        self.pinnedAt = pinnedAt
        self.expiresAt = expiresAt
    }

    public func isActive(at now: Date) -> Bool {
        guard now >= pinnedAt else { return false }
        if let expiresAt {
            return now <= expiresAt
        }
        return true
    }

    /// Whether `bundleIdentifier` names this app, however either was written.
    public func isApp(_ bundleIdentifier: String?) -> Bool {
        bundleIdentifier?.lowercased() == self.bundleIdentifier.lowercased()
    }

    public func toTargetApplication(fallbackPID: Int32 = 0) -> TargetApplication {
        TargetApplication(
            bundleIdentifier: bundleIdentifier,
            processIdentifier: processIdentifier ?? fallbackPID,
            localizedName: displayName
        )
    }
}

/// Resolves whether a ramble targets a pinned background app or the frontmost app.
public struct BackgroundTargetRouter: Sendable, Equatable {
    public var pinnedTarget: PinnedTargetApp?

    public init(pinnedTarget: PinnedTargetApp? = nil) {
        self.pinnedTarget = pinnedTarget
    }

    public func resolveTarget(
        frontmost: TargetApplication?,
        isPinnedAppRunning: Bool,
        now: Date = Date()
    ) -> (target: TargetApplication?, usedPinnedTarget: Bool) {
        if let pinnedTarget,
           isPinnedAppRunning,
           pinnedTarget.isActive(at: now) {
            // Already in front: that is the app itself, with the id and the
            // process it has now.
            if let frontmost, pinnedTarget.isApp(frontmost.bundleIdentifier) {
                return (frontmost, true)
            }
            return (pinnedTarget.toTargetApplication(), true)
        }
        return (frontmost, false)
    }
}
