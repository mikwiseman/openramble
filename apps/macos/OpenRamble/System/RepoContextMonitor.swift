import AppKit
import ApplicationServices
import DictationCore
import Foundation

/// Ephemeral RAM-only resolver that discovers the local repository directory for
/// Terminal and IDE windows without persisting or logging paths or file contents.
public enum RepoContextResolver {
    /// Returns true only for terminals and code editors where repo context,
    /// `@file` mentions, and spoken shell idioms apply.
    public static func isCodingTarget(_ target: TargetApplication?) -> Bool {
        let category = PromptModePolicy.category(for: target)
        return category == .terminal || category == .codeEditor
    }

    /// Best-effort AX read of the focused window's `kAXDocumentAttribute` file URL.
    /// Never persists or logs any path.
    @MainActor
    public static func focusedDocumentDirectory(for target: TargetApplication?) -> URL? {
        guard let target, isCodingTarget(target), target.processIdentifier > 0 else { return nil }
        let app = AXUIElementCreateApplication(target.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.05)

        var windowRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &windowRef) == .success,
              let windowRef,
              CFGetTypeID(windowRef) == AXUIElementGetTypeID()
        else { return nil }
        let window = windowRef as! AXUIElement

        var docRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXDocumentAttribute as CFString, &docRef) == .success,
              let raw = docRef as? String,
              !raw.isEmpty
        else { return nil }

        let url: URL?
        if raw.hasPrefix("file://") {
            url = URL(string: raw)
        } else if raw.hasPrefix("/") {
            url = URL(fileURLWithPath: raw)
        } else {
            url = nil
        }
        guard let fileURL = url, fileURL.isFileURL else { return nil }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: fileURL.path, isDirectory: &isDir) else { return nil }
        return isDir.boolValue ? fileURL : fileURL.deletingLastPathComponent()
    }

    /// Scans the git repository enclosing `directory` strictly in RAM.
    public static func scanIfRepository(at directory: URL) -> RepoContextSnapshot? {
        guard let root = RepoContextScanner.findRepositoryRoot(startingAt: directory) else {
            return nil
        }
        return RepoContextScanner.scan(repositoryRoot: root)
    }
}

/// Composes the roadmap deterministic text transforms (`SpokenShellIdioms`,
/// `RepoAtFileFormatter`, `SendItTargetPolicy`, and `ShapeSuffixDetector`) cleanly
/// around the shared core pipeline without altering conformance fixtures.
struct RoadmapTextPostProcessor: TextProcessing {
    let wrapped: any TextProcessing
    let target: TargetApplication?
    let category: ApplicationCategory
    let toneProfile: ToneProfile?
    let repoSnapshot: RepoContextSnapshot?
    let useRepoContext: Bool
    let formatShellIdioms: Bool
    let sendItPolicy: SendItTargetPolicy
    let defaultShapeRecipe: ShapeRecipe?
    let onDetectedShapeRecipe: (@Sendable (ShapeRecipe, String) -> Void)?

    func run(_ recognized: String) -> TextPipeline.Run {
        transform(wrapped.run(recognized))
    }

    func run(
        _ recognized: String,
        timedWords: [TimedWordSpan],
        scoreSpan: AcousticSpanScorer?
    ) -> TextPipeline.Run {
        transform(wrapped.run(recognized, timedWords: timedWords, scoreSpan: scoreSpan))
    }

    private func transform(_ base: TextPipeline.Run) -> TextPipeline.Run {
        var text = base.output.text
        var command = base.output.command

        guard !text.isEmpty, toneProfile != .literal else { return base }

        // 1. Apply Spoken Shell Idioms in terminals & code editors when enabled.
        if formatShellIdioms {
            text = SpokenShellIdioms.normalize(text, category: category)
        }

        // 2. Resolve unambiguous spoken filenames to @relative/path in coding apps.
        if useRepoContext,
           (category == .terminal || category == .codeEditor),
           let repoSnapshot,
           !repoSnapshot.relativeFilePaths.isEmpty {
            text = RepoAtFileFormatter.format(text, snapshot: repoSnapshot)
        }

        // 3. Enforce SendItTargetPolicy safety invariants for opt-in non-terminal apps.
        if command == nil, category != .terminal {
            let decision = sendItPolicy.evaluate(text: text, target: target)
            if decision.shouldSubmit {
                text = decision.strippedText
                command = .pressReturn
            }
        }

        // 4. Detect optional sentence-final spoken Shape It recipe cue (e.g. "as bullets"),
        // or apply the active Shape mode's default recipe while preserving untouched verbatim.
        let detected = ShapeSuffixDetector.detect(in: text)
        if let recipe = detected.recipe {
            let cleanBody = detected.cleanedText
            onDetectedShapeRecipe?(recipe, cleanBody)
            text = DeterministicRecipeShaper.shape(cleanBody, recipe: recipe)
        } else if let forcedRecipe = defaultShapeRecipe {
            let cleanBody = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleanBody.isEmpty {
                onDetectedShapeRecipe?(forcedRecipe, cleanBody)
                text = DeterministicRecipeShaper.shape(cleanBody, recipe: forcedRecipe)
            }
        }

        guard text != base.output.text || command != base.output.command else { return base }
        return TextPipeline.Run(
            output: TextPipeline.Output(text: text, command: command),
            provenance: PipelineProvenance(
                afterDictionary: base.provenance.afterDictionary,
                finalText: text,
                spans: base.provenance.spans
            )
        )
    }
}
