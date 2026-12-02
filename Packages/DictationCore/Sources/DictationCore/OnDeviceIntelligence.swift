import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Strictly on-device text transformation and structured meeting summarization
/// backed by Apple's `SystemLanguageModel` (macOS 26+ / iOS 26+).
///
/// Zero extra app download, zero network calls, and never invoked on default
/// dictation. Only runs when the user explicitly requests Edit Mode, a take
/// rewrite, or a meeting summary.
public enum OnDeviceIntelligenceError: Error, Sendable, Equatable, LocalizedError {
    case unavailable
    case emptyInput
    case emptyOutput
    case generationFailed(String)

    public var errorDescription: String? {
        switch self {
        case .unavailable:
            return L10n.tr("On-device Apple Intelligence is not available on this device.")
        case .emptyInput:
            return L10n.tr("Nothing to process.")
        case .emptyOutput:
            return L10n.tr("The on-device model returned no text.")
        case let .generationFailed(message):
            return message
        }
    }
}

public protocol OnDeviceIntelligenceServicing: Sendable {
    var isAvailable: Bool { get }
    func rewrite(text: String, instruction: String) async throws -> String
    func summarize(transcript: String, title: String?) async throws -> MeetingSummary
}

public struct OnDeviceIntelligence: OnDeviceIntelligenceServicing, Sendable {
    public enum Availability: Sendable, Equatable {
        case available
        case unsupportedOS
        case unavailable
    }

    public enum RewritePreset: String, CaseIterable, Identifiable, Sendable {
        case cleanUp
        case concise
        case bulletPoints
        case email
        case translateEnglish

        public var id: Self { self }

        public var title: String {
            switch self {
            case .cleanUp: return L10n.tr("Clean Up")
            case .concise: return L10n.tr("Make Concise")
            case .bulletPoints: return L10n.tr("Bullet Points")
            case .email: return L10n.tr("Short Email")
            case .translateEnglish: return L10n.tr("Translate to English")
            }
        }

        public var symbol: String {
            switch self {
            case .cleanUp: return "sparkles"
            case .concise: return "arrow.down.right.and.arrow.up.left"
            case .bulletPoints: return "list.bullet"
            case .email: return "envelope"
            case .translateEnglish: return "globe"
            }
        }

        public var instruction: String {
            switch self {
            case .cleanUp:
                return "Fix grammar, punctuation, and clarity while keeping the exact meaning, tone, and language."
            case .concise:
                return "Make this noticeably shorter and crisper while keeping every concrete fact and preserving the language."
            case .bulletPoints:
                return "Turn this into concise Markdown bullet points in the same language."
            case .email:
                return "Format this as a clear, concise, polite email in the same language."
            case .translateEnglish:
                return "Translate this faithfully into clear, natural English."
            }
        }
    }

    public init() {}

    public static var availability: Availability {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, iOS 26.0, *) {
            let model = SystemLanguageModel(
                useCase: .general,
                guardrails: .permissiveContentTransformations
            )
            return model.availability == .available ? .available : .unavailable
        }
        return .unsupportedOS
        #else
        return .unsupportedOS
        #endif
    }

    public static var isAvailable: Bool {
        availability == .available
    }

    public var isAvailable: Bool {
        Self.isAvailable
    }

    public func rewrite(text: String, instruction: String) async throws -> String {
        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedInstruction = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedText.isEmpty, !trimmedInstruction.isEmpty else {
            throw OnDeviceIntelligenceError.emptyInput
        }
        #if canImport(FoundationModels)
        guard #available(macOS 26.0, iOS 26.0, *) else {
            throw OnDeviceIntelligenceError.unavailable
        }
        let model = SystemLanguageModel(
            useCase: .general,
            guardrails: .permissiveContentTransformations
        )
        guard model.availability == .available else {
            throw OnDeviceIntelligenceError.unavailable
        }
        let session = LanguageModelSession(
            model: model,
            instructions: """
            You are a precise text editor. Follow the user's editing instruction on the provided text.
            Output ONLY the final revised text, with no commentary, preamble, quotes, or markdown fences.
            Preserve the original language unless the instruction explicitly asks to translate.
            """
        )
        let prompt = """
        Instruction:
        \(trimmedInstruction)

        Text:
        \(trimmedText)
        """
        do {
            let response = try await session.respond(to: Prompt(prompt))
            let revised = Self.cleanResponse(response.content)
            guard !revised.isEmpty else { throw OnDeviceIntelligenceError.emptyOutput }
            return revised
        } catch let error as OnDeviceIntelligenceError {
            throw error
        } catch {
            throw OnDeviceIntelligenceError.generationFailed(error.localizedDescription)
        }
        #else
        throw OnDeviceIntelligenceError.unavailable
        #endif
    }

    public func summarize(transcript: String, title: String? = nil) async throws -> MeetingSummary {
        let trimmed = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw OnDeviceIntelligenceError.emptyInput
        }
        #if canImport(FoundationModels)
        guard #available(macOS 26.0, iOS 26.0, *) else {
            throw OnDeviceIntelligenceError.unavailable
        }
        let model = SystemLanguageModel(
            useCase: .general,
            guardrails: .permissiveContentTransformations
        )
        guard model.availability == .available else {
            throw OnDeviceIntelligenceError.unavailable
        }

        let chunks = Self.chunkTranscript(trimmed, maxCharacters: 8_500)
        do {
            let sourceForFinalPass: String
            if chunks.count == 1 {
                sourceForFinalPass = chunks[0]
            } else {
                var partialNotes: [String] = []
                for (index, chunk) in chunks.enumerated() {
                    let chunkSession = LanguageModelSession(
                        model: model,
                        instructions: """
                        Extract concise factual notes from this excerpt of a transcript.
                        Keep key points, concrete decisions, action items with owners, and open questions.
                        Write in the same language as the transcript. Do not invent facts.
                        """
                    )
                    let note = try await chunkSession.respond(
                        to: Prompt("Part \(index + 1) of \(chunks.count):\n\n\(chunk)")
                    )
                    let cleaned = note.content.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !cleaned.isEmpty {
                        partialNotes.append(cleaned)
                    }
                }
                sourceForFinalPass = partialNotes.joined(separator: "\n\n---\n\n")
            }

            let titleLine = title.map { "Title: \($0)\n\n" } ?? ""
            let finalSession = LanguageModelSession(
                model: model,
                instructions: """
                Produce an accurate, concise structured summary of the transcript.
                Write in the primary language of the transcript. Never invent facts, owners, or decisions.
                Leave lists empty when the transcript contains none.
                """
            )
            let response = try await finalSession.respond(
                to: Prompt("\(titleLine)Transcript:\n\(sourceForFinalPass)"),
                generating: GenerableMeetingSummary.self
            )
            let generated = response.content
            return MeetingSummary(
                overview: generated.overview.trimmingCharacters(in: .whitespacesAndNewlines),
                decisions: generated.decisions.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty },
                actionItems: generated.actionItems.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty },
                openQuestions: generated.openQuestions.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty },
                generatedAt: Date()
            )
        } catch let error as OnDeviceIntelligenceError {
            throw error
        } catch {
            throw OnDeviceIntelligenceError.generationFailed(error.localizedDescription)
        }
        #else
        throw OnDeviceIntelligenceError.unavailable
        #endif
    }

    /// Splits a long transcript cleanly on paragraph or line boundaries so each
    /// chunk fits comfortably inside the on-device context window.
    public static func chunkTranscript(_ text: String, maxCharacters: Int = 8_500) -> [String] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let limit = max(500, maxCharacters)
        guard trimmed.count > limit else { return [trimmed] }

        var chunks: [String] = []
        var current = ""
        for line in trimmed.split(separator: "\n", omittingEmptySubsequences: false) {
            let piece = String(line)
            if current.isEmpty {
                if piece.count <= limit {
                    current = piece
                } else {
                    chunks.append(contentsOf: splitOversizedLine(piece, limit: limit))
                }
            } else if current.count + 1 + piece.count <= limit {
                current += "\n" + piece
            } else {
                chunks.append(current)
                if piece.count <= limit {
                    current = piece
                } else {
                    chunks.append(contentsOf: splitOversizedLine(piece, limit: limit))
                    current = ""
                }
            }
        }
        if !current.isEmpty { chunks.append(current) }
        return chunks
    }

    private static func splitOversizedLine(_ line: String, limit: Int) -> [String] {
        var result: [String] = []
        var current = ""
        for word in line.split(whereSeparator: \.isWhitespace) {
            let token = String(word)
            if current.isEmpty {
                current = token
            } else if current.count + 1 + token.count <= limit {
                current += " " + token
            } else {
                result.append(current)
                current = token
            }
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    static func cleanResponse(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("```"), text.hasSuffix("```") {
            let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
            if lines.count >= 2 {
                text = lines.dropFirst().dropLast().joined(separator: "\n")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return text
    }
}

#if canImport(FoundationModels)
@available(macOS 26.0, iOS 26.0, *)
@Generable(description: "Structured summary of a meeting or voice note transcript")
private struct GenerableMeetingSummary {
    @Guide(description: "A concise 1 to 3 sentence overview of what was discussed.")
    var overview: String

    @Guide(description: "Key decisions explicitly agreed upon, or empty if none.")
    var decisions: [String]

    @Guide(description: "Concrete action items with owners if mentioned, or empty if none.")
    var actionItems: [String]

    @Guide(description: "Open questions or unresolved topics, or empty if none.")
    var openQuestions: [String]
}
#endif
