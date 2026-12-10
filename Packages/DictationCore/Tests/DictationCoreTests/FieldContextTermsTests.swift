import DictationCore
import XCTest

final class FieldContextTermsTests: XCTestCase {
    func testExtractsCodeIdentifiersFilenamesAcronymsAndBackticks() {
        let text = """
        Fix `LocalTranscriber` in AppState.swift so greedy_tdt_batch matches ORE.
        Compare FluidVoice Pro and GigaAM-v4 on WER and GGUF latency with @mikwiseman.
        """
        let terms = FieldContextTerms.extract(from: text)

        XCTAssertTrue(terms.contains("LocalTranscriber"), "\(terms)")
        XCTAssertTrue(terms.contains("AppState.swift"), "\(terms)")
        XCTAssertTrue(terms.contains("greedy_tdt_batch"), "\(terms)")
        XCTAssertTrue(terms.contains("FluidVoice"), "\(terms)")
        XCTAssertTrue(terms.contains("GigaAM-v4"), "\(terms)")
        XCTAssertTrue(terms.contains("ORE"), "\(terms)")
        XCTAssertTrue(terms.contains("WER"), "\(terms)")
        XCTAssertTrue(terms.contains("GGUF"), "\(terms)")
        XCTAssertTrue(terms.contains("@mikwiseman"), "\(terms)")
    }

    func testExtractsLatinAndCyrillicProperNounsWhileSkippingStopWords() {
        let text = "Hello there. Please send the update to Mik Wiseman about Hyperstack and Сбер."
        let terms = FieldContextTerms.extract(from: text)

        XCTAssertTrue(terms.contains("Mik Wiseman"), "\(terms)")
        XCTAssertTrue(terms.contains("Hyperstack"), "\(terms)")
        XCTAssertTrue(terms.contains("Сбер"), "\(terms)")
        XCTAssertFalse(terms.contains("Hello"), "\(terms)")
        XCTAssertFalse(terms.contains("Please"), "\(terms)")
    }

    func testSkipsUrlsSecretsAndLongHexHashes() {
        let text = """
        Visit https://example.com/secret?token=abc123
        Use key sk-1234567890abcdef and commit 86f111aa2b3c4d5e6f and API_KEY=secret123
        Keep `OpenRamble` visible.
        """
        let terms = FieldContextTerms.extract(from: text)

        XCTAssertEqual(terms, ["OpenRamble"])
    }

    func testInspectsOnlyTailWindowAndPrefersRecentTermsWhenCapped() {
        let oldPrefix = String(repeating: "OldIdentifier ", count: 350) // > 4,000 chars
        let recent = "Edit RecentSymbol and NewerWidget in WidgetView.swift"
        let terms = FieldContextTerms.extract(from: oldPrefix + recent, maxTerms: 3, maxCharacters: 500)

        XCTAssertFalse(terms.contains("OldIdentifier"))
        XCTAssertEqual(Set(terms), Set(["RecentSymbol", "NewerWidget", "WidgetView.swift"]))
    }

    func testMergeKeepsUserDictionaryFirstAndDeduplicatesCaseInsensitively() {
        let merged = FieldContextTerms.merge(
            dictionary: ["OpenRamble", "Parakeet"],
            fieldContext: ["openramble", "LocalTranscriber", "GigaAM-v4"],
            projectContext: ["localtranscriber", "billing.ts"],
            maxTotal: 5
        )
        XCTAssertEqual(merged, ["OpenRamble", "Parakeet", "LocalTranscriber", "GigaAM-v4", "billing.ts"])
    }

    // MARK: - Ephemeral project context extraction

    func testExtractsProjectTermsFromGitRepoBranchDocsAndDictationGlossary() throws {
        let repo = FileManager.default.temporaryDirectory
            .appending(path: "project-ctx-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: repo) }

        func git(_ args: [String]) throws {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            proc.arguments = ["-C", repo.path] + args
            proc.standardOutput = Pipe()
            proc.standardError = Pipe()
            try proc.run()
            proc.waitUntilExit()
            XCTAssertEqual(proc.terminationStatus, 0, "git \(args.joined(separator: " ")) failed")
        }

        try git(["init", "-b", "feat/v4-longtake-mcp"])
        try git(["config", "user.email", "test@example.com"])
        try git(["config", "user.name", "Test"])

        let srcDir = repo.appending(path: "src/billing", directoryHint: .isDirectory)
        let ghDir = repo.appending(path: ".github", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: ghDir, withIntermediateDirectories: true)

        try Data("export const invoice = 1;\n".utf8)
            .write(to: srcDir.appending(path: "billing.ts"))
        try Data("struct FieldContextTerms {}\n".utf8)
            .write(to: srcDir.appending(path: "FieldContextTerms.swift"))
        try Data("# HyperWidget\nUses `FastConformer` and `OpenRamble` locally.\n".utf8)
            .write(to: repo.appending(path: "README.md"))
        try Data("Never log `sk-secret1234567890` in `OreAdapter`.\n".utf8)
            .write(to: repo.appending(path: "CLAUDE.md"))
        try Data("Keep `DictationOverlay` minimal.\n".utf8)
            .write(to: repo.appending(path: "AGENTS.md"))
        try Data("# Project vocabulary\n- WaiPay\n- `Kubernetes` — orchestration\n- GigaAM-v4\n".utf8)
            .write(to: ghDir.appending(path: "dictation.md"))

        try git(["add", "."])

        let context = ProjectContext.extract(from: repo)

        XCTAssertEqual(context.branchName, "feat/v4-longtake-mcp")
        XCTAssertTrue(context.filePaths.contains("src/billing/billing.ts"), "\(context.filePaths)")
        XCTAssertTrue(context.filePaths.contains("src/billing/FieldContextTerms.swift"), "\(context.filePaths)")

        // .github/dictation.md terms arrive first
        XCTAssertTrue(context.terms.contains("WaiPay"), "\(context.terms)")
        XCTAssertTrue(context.terms.contains("Kubernetes"), "\(context.terms)")
        XCTAssertTrue(context.terms.contains("GigaAM-v4"), "\(context.terms)")
        // Branch, tracked filenames, and project docs are extracted
        XCTAssertTrue(context.terms.contains("longtake"), "\(context.terms)")
        XCTAssertTrue(context.terms.contains("billing.ts"), "\(context.terms)")
        XCTAssertTrue(context.terms.contains("FieldContextTerms"), "\(context.terms)")
        XCTAssertTrue(context.terms.contains("FastConformer"), "\(context.terms)")
        XCTAssertTrue(context.terms.contains("OreAdapter"), "\(context.terms)")
        XCTAssertTrue(context.terms.contains("DictationOverlay"), "\(context.terms)")
        // Secrets are strictly skipped
        XCTAssertFalse(context.terms.contains("sk-secret1234567890"))
    }

    // MARK: - Coding-agent @path resolver

    func testCodingAgentPathResolverRewritesUniqueFilenamesAndSpokenDotForms() {
        let files = [
            "src/billing/billing.ts",
            "Packages/DictationCore/Sources/DictationCore/FieldContextTerms.swift",
            "apps/web/src/index.ts",
            "apps/api/src/index.ts",
        ]
        let cursor = TargetApplication(
            bundleIdentifier: "com.todesktop.230313mzl4w4u92",
            processIdentifier: 100,
            localizedName: "Cursor"
        )
        let codex = TargetApplication(
            bundleIdentifier: "com.openai.codex",
            processIdentifier: 101,
            localizedName: "Codex"
        )
        let claude = TargetApplication(
            bundleIdentifier: "com.anthropic.claudefordesktop",
            processIdentifier: 102,
            localizedName: "Claude"
        )
        let notes = TargetApplication(
            bundleIdentifier: "com.apple.notes",
            processIdentifier: 103,
            localizedName: "Notes"
        )
        let terminalWithClaude = TargetApplication(
            bundleIdentifier: "com.mitchellh.ghostty",
            processIdentifier: 104,
            localizedName: "Ghostty"
        )

        // Unique spoken "dot" form -> @path in Cursor
        XCTAssertEqual(
            CodingAgentPathResolver.resolve(
                in: "Open billing dot ts and check field context terms dot swift.",
                filePaths: files,
                target: cursor
            ),
            "Open @src/billing/billing.ts and check @Packages/DictationCore/Sources/DictationCore/FieldContextTerms.swift."
        )

        // Unique written filename -> @path in Codex and Claude, ambiguous index.ts left untouched
        XCTAssertEqual(
            CodingAgentPathResolver.resolve(
                in: "Compare billing.ts with index.ts and web/src/index.ts.",
                filePaths: files,
                target: codex
            ),
            "Compare @src/billing/billing.ts with index.ts and @apps/web/src/index.ts."
        )
        XCTAssertEqual(
            CodingAgentPathResolver.resolve(
                in: "Already tagged @src/billing/billing.ts and https://example.com/billing.ts stay safe.",
                filePaths: files,
                target: claude
            ),
            "Already tagged @src/billing/billing.ts and https://example.com/billing.ts stay safe."
        )

        // Terminal running Claude Code gets @path; plain Notes app does not
        XCTAssertTrue(CodingAgentPathResolver.supportsAtPathMentions(for: terminalWithClaude, windowTitle: "claude — openramble"))
        XCTAssertFalse(CodingAgentPathResolver.supportsAtPathMentions(for: terminalWithClaude, windowTitle: "zsh"))
        XCTAssertEqual(
            CodingAgentPathResolver.resolve(
                in: "Open billing dot ts.",
                filePaths: files,
                target: notes
            ),
            "Open billing dot ts."
        )
    }
}
