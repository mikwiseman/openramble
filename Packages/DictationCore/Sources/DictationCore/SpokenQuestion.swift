import Foundation

/// A question that an AI app asks through `openramble listen --question`. It stands in the small
/// window until the person answers it aloud, and only the app that asked gets the words.
public struct SpokenQuestion: Codable, Equatable, Sendable {
    public let id: UUID
    public let text: String
    /// Who asks, by the name that the person knows: "Claude Code".
    public let from: String?
    /// The process that waits. Once it is gone, nobody wants the answer any more.
    public let asker: Int32

    /// What the small window has room for.
    public static let longestText = 300
    public static let longestName = 40

    /// Nil where nothing is asked.
    public init?(_ text: String, from: String?, asker: Int32, id: UUID = UUID()) {
        guard let text = Self.line(text, atMost: Self.longestText) else { return nil }
        self.id = id
        self.text = text
        self.from = from.flatMap { Self.line($0, atMost: Self.longestName) }
        self.asker = asker
    }

    /// Whoever writes the file decides what is in it, so it is cut to size once more where it is read.
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        guard let question = Self(
            try values.decode(String.self, forKey: .text), from: try values.decodeIfPresent(String.self, forKey: .from),
            asker: try values.decode(Int32.self, forKey: .asker), id: try values.decode(UUID.self, forKey: .id)
        ) else { throw DecodingError.dataCorruptedError(forKey: .text, in: values, debugDescription: "nothing is asked") }
        self = question
    }

    /// One line, without the characters that nobody sees and that can turn a sentence round.
    private static func line(_ text: String, atMost length: Int) -> String? {
        let seen = text.unicodeScalars.compactMap { scalar -> Unicode.Scalar? in
            switch scalar.properties.generalCategory {
            case .control, .lineSeparator, .paragraphSeparator: " "
            // These two join letters in Persian and people in emoji.
            case .format where scalar != "\u{200C}" && scalar != "\u{200D}": nil
            default: scalar
            }
        }
        let line = String(String.UnicodeScalarView(seen)).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard line.unicodeScalars.contains(where: { !$0.properties.isDefaultIgnorableCodePoint && $0 != " " }) else { return nil }
        return line.count > length ? line.prefix(length - 1) + "…" : line
    }
}

/// Where a question and its answer cross between the command and the app: a folder that only this
/// user account can read. Every file in it lives for a moment, and whoever reads it takes it away.
/// The words never go into a notification, which every app on this Mac could hear.
public struct QuestionPost: Sendable {
    public enum Reply: Codable, Equatable, Sendable {
        case words(String)
        case notNow
    }

    /// How it ended for whoever asked.
    public enum Ending: Equatable, Sendable {
        case reply(Reply)
        /// Ramble did not take the question in time.
        case notTaken
        case nobodyAnswered
        /// Nobody waits for the answer any more, or nobody can give it.
        case givenUp
    }

    /// Nobody took the answer: the app that asked is gone.
    public struct NotTaken: Error, Equatable { public init() {} }

    private let folder: URL

    /// - Parameter support: Ramble's own folder in Application Support.
    public init(support: URL) {
        folder = support.appending(path: "Questions", directoryHint: .isDirectory)
    }

    private func question(_ id: UUID) -> URL { folder.appending(path: "\(id.uuidString).question.json") }
    private func reply(_ id: UUID) -> URL { folder.appending(path: "\(id.uuidString).reply.json") }

    private func put(_ value: some Encodable, at url: URL) throws {
        try LocalFile.ensurePrivateDirectory(at: folder)
        try LocalFile.writeOutOfBackup(JSONEncoder().encode(value), to: url)
    }

    /// Renaming it is what makes it one's own: only one of two can.
    private func take<Value: Decodable>(_ type: Value.Type, at url: URL) -> Value? {
        let mine = url.appendingPathExtension("taken")
        guard (try? FileManager.default.moveItem(at: url, to: mine)) != nil else { return nil }
        defer { try? LocalFile.removeFileIfPresent(at: mine) }
        return (try? LocalFile.read(mine)).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }

    // MARK: The command

    /// Asks, and waits for the reply.
    /// - Parameters:
    ///   - pickup: how long Ramble may take to pick the question up.
    ///   - tell: tells Ramble that there is one.
    ///   - isWanted: whether both sides are still there.
    ///   - deliver: hands the words on. Ramble hears that they arrived only once that is done.
    public func ask(
        _ question: SpokenQuestion, for patience: Duration, pickup: Duration = .seconds(3), beat: Duration = .milliseconds(50),
        tell: () -> Void, isWanted: () -> Bool = { true }, deliver: (String) throws -> Void = { _ in }
    ) async throws -> Ending {
        let asked = self.question(question.id), answered = reply(question.id)
        try put(question, at: asked)
        defer {
            try? LocalFile.removeFileIfPresent(at: asked)
            try? LocalFile.removeFileIfPresent(at: answered)
        }
        tell()
        let start = ContinuousClock.now
        while true {
            guard isWanted() else { return .givenUp }
            let waited = start.duration(to: .now)
            if waited >= pickup, FileManager.default.fileExists(atPath: asked.path) { return .notTaken }
            if waited >= patience { return .nobodyAnswered }
            if let reply = take(Reply.self, at: answered) {
                guard isWanted() else { return .givenUp }
                guard start.duration(to: .now) < patience else { return .nobodyAnswered }
                try Task.checkCancellation()
                if case let .words(words) = reply { try deliver(words) }
                try LocalFile.writeOutOfBackup(Data(), to: answered.appendingPathExtension("received"))
                return .reply(reply)
            }
            try await Task.sleep(for: min(beat, patience - waited))
        }
    }

    // MARK: The app

    /// The question, which is Ramble's from now on.
    public func takeQuestion(_ id: UUID) -> SpokenQuestion? {
        take(SpokenQuestion.self, at: question(id)).flatMap { $0.id == id ? $0 : nil }
    }

    /// Returns once whoever asked says that it arrived. Otherwise nothing of it stays, and it throws.
    public func give(_ reply: Reply, to question: SpokenQuestion, within limit: Duration = .seconds(1)) async throws {
        let answered = self.reply(question.id)
        let receipt = answered.appendingPathExtension("received")
        guard !Task.isCancelled, ProcessLife.isRunning(question.asker) else { throw NotTaken() }
        try put(reply, at: answered)
        defer {
            try? LocalFile.removeFileIfPresent(at: answered)
            try? LocalFile.removeFileIfPresent(at: answered.appendingPathExtension("taken"))
            try? LocalFile.removeFileIfPresent(at: receipt)
        }
        let start = ContinuousClock.now
        // An answer that is gone proves nothing: whoever asked may have ended with it in hand.
        while !FileManager.default.fileExists(atPath: receipt.path) {
            if start.duration(to: .now) >= limit || Task.isCancelled || !ProcessLife.isRunning(question.asker) {
                // A command may have written its receipt just before exiting.
                guard FileManager.default.fileExists(atPath: receipt.path) else { throw NotTaken() }
                return
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    /// What was asked while Ramble was starting. Whatever else lies there, a crash has left.
    public func takeAll() -> [SpokenQuestion] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.compactMap { file in
            if file.lastPathComponent.hasSuffix(".question.json") { return take(SpokenQuestion.self, at: file) }
            try? LocalFile.removeFileIfPresent(at: file)
            return nil
        }
    }
}

public enum ProcessLife {
    /// Another account's process counts, too: it may not be signalled, and it is there.
    public static func isRunning(_ id: Int32) -> Bool { id > 0 && (kill(id, 0) == 0 || errno == EPERM) }
}
