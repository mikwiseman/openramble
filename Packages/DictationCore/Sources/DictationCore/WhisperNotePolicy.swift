import Foundation

/// The AI apps that are told which words were whispered. The person picks them
/// one by one, and with none picked the note is off.
///
/// Only apps from this list can be picked, whatever is stored: the line is for an
/// AI, and nobody wants it in a mail, a chat or a document.
public struct WhisperNotePolicy: Codable, Sendable, Equatable {
    public static let apps: [SendItAppRule] = [
        SendItAppRule(bundleIdentifier: "com.anthropic.claudefordesktop", displayName: "Claude", isEnabled: false),
        SendItAppRule(bundleIdentifier: "com.openai.chat", displayName: "ChatGPT", isEnabled: false),
        SendItAppRule(bundleIdentifier: "com.todesktop.230313mzl4w4u92", displayName: "Cursor", isEnabled: false),
        SendItAppRule(bundleIdentifier: "com.google.antigravity", displayName: "Antigravity", isEnabled: false),
        SendItAppRule(bundleIdentifier: "com.exafunction.windsurf", displayName: "Windsurf", isEnabled: false),
    ]

    /// ChatGPT with Codex inside came under an identifier of its own.
    private static let sameApp = ["com.openai.codex": "com.openai.chat"]

    public private(set) var bundleIdentifiers: Set<String>

    public init(bundleIdentifiers: Set<String> = []) {
        self.bundleIdentifiers = Set(bundleIdentifiers.compactMap(Self.known))
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(bundleIdentifiers: try values.decode(Set<String>.self, forKey: .bundleIdentifiers))
    }

    public mutating func setEnabled(_ enabled: Bool, forBundleIdentifier bundleIdentifier: String) {
        guard let app = Self.known(bundleIdentifier) else { return }
        if enabled { bundleIdentifiers.insert(app) } else { bundleIdentifiers.remove(app) }
    }

    /// Nothing is pasted for somebody who takes the words themselves, so there is no line either.
    public func isEnabled(for target: TargetApplication?) -> Bool {
        guard let target, target.takesWords == nil, let app = target.bundleIdentifier.flatMap(Self.known) else { return false }
        return bundleIdentifiers.contains(app)
    }

    /// The identifier that the list has the app under. Nil for every other app.
    private static func known(_ bundleIdentifier: String) -> String? {
        let own = bundleIdentifier.lowercased()
        let listed = sameApp[own] ?? own
        return apps.contains { $0.bundleIdentifier == listed } ? listed : nil
    }
}

/// Keeps a quiet office plain: of several dictations whispered from beginning to
/// end, only the first has something to tell. Lives in memory alone.
public struct WhisperStreak: Sendable {
    /// Whoever whispers again so much later does it for a reason of its own.
    public static let longestGap: Duration = .seconds(300)

    private var last: (at: ContinuousClock.Instant, microphone: TakeMicrophone?)?

    public init() {}

    /// Whether another whole whisper now only goes on with one that was told already.
    public func isInOne(at now: ContinuousClock.Instant, on microphone: TakeMicrophone?) -> Bool {
        guard let last else { return false }
        return last.microphone == microphone && last.at.duration(to: now) <= Self.longestGap
    }

    /// The words of a take went in. One in an ordinary voice, or partly in one, ends the row.
    public mutating func landed(isWhole: Bool, at now: ContinuousClock.Instant, on microphone: TakeMicrophone?) {
        last = isWhole ? (now, microphone) : nil
    }
}

/// Where the controller gets the line from. The sound is heard beside the
/// recognizer and nobody waits for it: what isn't known when the words go in is left out.
public struct WhisperNoteSource: Sendable {
    /// Whether this app gets the line. Asked when the key is up, and again right before the words go in.
    public let isWanted: @MainActor @Sendable (TargetApplication?) -> Bool
    /// Hears a whole take, 16 kHz. Nil where nothing is sure.
    public let listen: @Sendable ([Float]) async -> WhisperedParts?
    /// The line itself, in the language of the words above it.
    public let line: @MainActor @Sendable (WhisperNote, _ text: String) -> String

    public init(
        isWanted: @escaping @MainActor @Sendable (TargetApplication?) -> Bool,
        listen: @escaping @Sendable ([Float]) async -> WhisperedParts?,
        line: @escaping @MainActor @Sendable (WhisperNote, _ text: String) -> String
    ) {
        self.isWanted = isWanted
        self.listen = listen
        self.line = line
    }

    @MainActor func listen(to samples: [Float]?, of take: TakeScope, for target: TargetApplication?) {
        guard let samples, isWanted(target?.reportedLate?() ?? target) else { return }
        let answer = ReadyLatch<WhisperedParts?>()
        take.whispers = answer
        let hearing = Task.detached { [listen] in answer.resolve(await listen(samples)) }
        take.addCancelHandler { hearing.cancel() }
    }
}
