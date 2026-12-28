import DictationCore
import Foundation
import RambleCore

/// The text pipeline, run by the shared core.
///
/// This is the point of the cross-platform work: the rules that turn recognized
/// speech into text a person sees are written once and every platform runs the
/// same ones. Until now the Mac had its own copy and Windows had another.
///
/// `DictationCore` keeps its Swift pipeline, and that is deliberate rather than
/// leftover. The conformance fixtures are recordings of it, and they are what
/// proves the two implementations agree — if the package delegated here too,
/// the fixtures would be recordings of the thing they are meant to check.
struct SharedCorePipeline: TextProcessing {
    let replacements: [DictionaryReplacement]
    let snippets: [VoiceSnippet]
    private(set) var allowPressReturnCommand: Bool
    /// "Scratch that" removes a sentence when dictating; a meeting transcript
    /// keeps what was said.
    let spokenCorrections: Bool
    /// Prose apps get paragraph breaks; verbatim apps never get a newline they
    /// did not ask for.
    let mode: PromptMode
    /// Context for gated built-in pack and English phonetic candidate retrieval.
    let context: DictationContext
    /// Optional deterministic tone/casing profile (`nil` preserves legacy output).
    let toneProfile: ToneProfile?
    private let needsWordContext: Bool

    init(
        replacements: [DictionaryReplacement],
        snippets: [VoiceSnippet] = [],
        allowPressReturnCommand: Bool = false,
        spokenCorrections: Bool = true,
        mode: PromptMode = .verbatim,
        context: DictationContext = .empty,
        toneProfile: ToneProfile? = nil
    ) {
        self.replacements = replacements
        needsWordContext = replacements.contains(where: \.needsWordContext)
        self.snippets = snippets
        self.allowPressReturnCommand = allowPressReturnCommand
        self.spokenCorrections = spokenCorrections
        self.mode = mode
        self.context = context
        self.toneProfile = toneProfile
    }

    var isWordForWord: Bool { toneProfile == .literal }

    var withoutReturn: any TextProcessing {
        var copy = self
        copy.allowPressReturnCommand = false
        return copy
    }

    func run(_ recognized: String) -> TextPipeline.Run {
        run(recognized, timedWords: [], scoreSpan: nil)
    }

    func run(
        _ recognized: String,
        timedWords: [TimedWordSpan],
        scoreSpan: AcousticSpanScorer?
    ) -> TextPipeline.Run {
        // This version of the shared dictionary replaces a phrase everywhere.
        // Only the Swift pipeline checks each little word in its own context.
        if needsWordContext {
            return TextPipeline(
                replacements: replacements, snippets: snippets, allowPressReturnCommand: allowPressReturnCommand,
                spokenCorrections: spokenCorrections, mode: mode, context: context, toneProfile: toneProfile
            ).run(recognized, timedWords: timedWords, scoreSpan: scoreSpan)
        }
        let ffiAppCategory: FfiContextAppCategory
        switch context.appCategory {
        case .general: ffiAppCategory = .general
        case .codeEditor: ffiAppCategory = .codeEditor
        case .terminal: ffiAppCategory = .terminal
        case .aiChat: ffiAppCategory = .aiChat
        }
        let ffiToneProfile: FfiToneProfile? = toneProfile.map {
            switch $0 {
            case .casual: return .casual
            case .prose: return .prose
            case .codeTerminal: return .codeTerminal
            case .literal: return .literal
            }
        }
        let ffiReplacements = replacements.map {
            FfiReplacement(
                id: $0.id.uuidString,
                spoken: $0.spoken,
                written: $0.written,
                inflects: $0.inflects,
                noAcousticBoost: $0.noAcousticBoost,
                allowsPhoneticMatching: $0.allowsPhoneticMatching
            )
        }
        let ffiSnippets = snippets.map {
            FfiSnippet(
                id: $0.id.uuidString,
                trigger: $0.trigger,
                expansion: $0.expansion
            )
        }
        let ffiContext = FfiDictationContext(
            fieldTerms: context.fieldTerms,
            appCategory: ffiAppCategory,
            recentTerms: context.recentTerms,
            useBuiltInPack: context.useBuiltInPack,
            leavesYoOut: context.leavesYoOut,
            writesYouLarge: context.writesYouLarge,
            ownNames: context.ownNames
        )
        let result: FfiTextResult
        if !timedWords.isEmpty {
            result = processTextWithAcousticAndTone(
                recognized: recognized,
                replacements: ffiReplacements,
                snippets: ffiSnippets,
                allowPressReturnCommand: allowPressReturnCommand,
                phoneticMatching: true,
                spokenCorrections: spokenCorrections,
                mode: mode == .prose ? .prose : .verbatim,
                context: ffiContext,
                timedWords: timedWords.map {
                    FfiTimedWordSpan(text: $0.text, startMs: $0.startMs, endMs: $0.endMs)
                },
                scorer: scoreSpan.map(ClosureAcousticSpanScorer.init),
                toneProfile: ffiToneProfile
            )
        } else {
            result = processTextWithTone(
                recognized: recognized,
                replacements: ffiReplacements,
                snippets: ffiSnippets,
                allowPressReturnCommand: allowPressReturnCommand,
                phoneticMatching: true,
                spokenCorrections: spokenCorrections,
                mode: mode == .prose ? .prose : .verbatim,
                context: ffiContext,
                toneProfile: ffiToneProfile
            )
        }

        return TextPipeline.Run(
            output: TextPipeline.Output(
                text: result.text,
                command: result.command.map {
                    switch $0 {
                    case .pressReturn: return TrailingCommand.pressReturn
                    case .newLine: return TrailingCommand.newLine
                    }
                }
            ),
            provenance: PipelineProvenance(
                afterDictionary: result.afterDictionary,
                finalText: result.text,
                spans: result.spans.map {
                    ProtectedSpan(
                        kind: $0.kind.asDictationCore,
                        // Character offsets on both sides. The core counts in
                        // characters precisely so this conversion is an identity
                        // rather than a place to lose a Cyrillic prefix.
                        range: Int($0.start)..<Int($0.end),
                        text: $0.text
                    )
                }
            )
        )
    }
}

private final class ClosureAcousticSpanScorer: FfiAcousticSpanScorer {
    private let scorer: AcousticSpanScorer

    init(_ scorer: @escaping AcousticSpanScorer) {
        self.scorer = scorer
    }

    func scoreSpan(text: String, startMs: Int64, endMs: Int64) -> Float? {
        scorer(text, startMs, endMs)
    }
}

private extension FfiSpanKind {
    var asDictationCore: ProtectedSpan.Kind {
        switch self {
        case .backticks: return .backticks
        case .path: return .path
        case .flag: return .flag
        case .identifier: return .identifier
        }
    }
}

/// Ends the finished text with a space, when the person asked for one.
///
/// A wrapper rather than a stage inside the pipeline, and deliberately: the
/// pipeline is the shared core's, recorded case by case in the conformance
/// fixtures, and a personal preference has no business inside a recording. The
/// polisher's whole job is to trim trailing whitespace, so this can only come
/// after it — which is exactly what wrapping means.
struct TrailingSpacePipeline: TextProcessing {
    let wrapped: any TextProcessing
    let appendsSpace: Bool

    var isWordForWord: Bool { wrapped.isWordForWord }

    var withoutReturn: any TextProcessing {
        TrailingSpacePipeline(wrapped: wrapped.withoutReturn, appendsSpace: appendsSpace)
    }

    func run(_ recognized: String) -> TextPipeline.Run {
        appendSpaceIfNeeded(to: wrapped.run(recognized))
    }

    func run(
        _ recognized: String,
        timedWords: [TimedWordSpan],
        scoreSpan: AcousticSpanScorer?
    ) -> TextPipeline.Run {
        appendSpaceIfNeeded(to: wrapped.run(recognized, timedWords: timedWords, scoreSpan: scoreSpan))
    }

    private func appendSpaceIfNeeded(to run: TextPipeline.Run) -> TextPipeline.Run {
        guard appendsSpace, !run.output.text.isEmpty else { return run }
        // Not after a line break: "new line" already ended the text where the
        // person wanted it, and a space after it is an indent nobody asked for.
        guard !run.output.text.hasSuffix("\n") else { return run }

        let spaced = TextPipeline.Output(
            text: run.output.text + " ",
            command: run.output.command
        )
        // Provenance follows the text it describes, or the edit watcher would
        // be comparing against something never inserted.
        return TextPipeline.Run(
            output: spaced,
            provenance: PipelineProvenance(
                afterDictionary: run.provenance.afterDictionary,
                finalText: spaced.text,
                spans: run.provenance.spans
            )
        )
    }
}
