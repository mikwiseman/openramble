import XCTest
@testable import DictationCore

final class RepoContextScannerTests: XCTestCase {
    func testPureExtractorCollectsGlossaryBranchSymbolsAndFilenamesWhileFilteringSecrets() {
        let snapshot = RepoContextScanner.extract(
            filePaths: [
                "Packages/DictationCore/Sources/DictationCore/RepoContextScanner.swift",
                "engine/src/ore_metal.m",
                "README.md",
            ],
            branchName: "feat/track-3-whisper-calibration",
            claudeMD: "Use `OreAdapter` and `whisper_gain_scale` when testing FastConformer. Never leak sk-secret1234567890abcdef.",
            agentsMD: "Deploy `SparkleUpdater` via `ship.sh`.",
            dictationGlossaryMD: """
            # Repo Glossary
            - OpenRamble — local voice dictation
            - Bauspiel, WaiWai
            1. `TS-FastConformer`
            """
        )

        XCTAssertEqual(snapshot.branchName, "feat/track-3-whisper-calibration")
        XCTAssertTrue(snapshot.glossaryTerms.contains("OpenRamble"))
        XCTAssertTrue(snapshot.glossaryTerms.contains("Bauspiel"))
        XCTAssertTrue(snapshot.glossaryTerms.contains("WaiWai"))
        XCTAssertTrue(snapshot.glossaryTerms.contains("TS-FastConformer"))
        XCTAssertTrue(snapshot.filenames.contains("RepoContextScanner.swift"))
        XCTAssertTrue(snapshot.filenames.contains("ore_metal.m"))
        XCTAssertTrue(snapshot.symbols.contains("OreAdapter"))
        XCTAssertTrue(snapshot.symbols.contains("whisper_gain_scale"))
        XCTAssertTrue(snapshot.symbols.contains("FastConformer"))
        XCTAssertTrue(snapshot.allBoostTerms.contains("OpenRamble"))
        XCTAssertTrue(snapshot.allBoostTerms.contains("calibration"))
        XCTAssertFalse(snapshot.allBoostTerms.contains(where: { $0.hasPrefix("sk-") }))
    }

    func testRepoAtFileFormatterRewritesUnambiguousMentionsAndLeavesAmbiguousUntouched() {
        let paths = [
            "Packages/DictationCore/Sources/DictationCore/RepoContextScanner.swift",
            "apps/macos/OpenRamble/AppState.swift",
            "Packages/DictationCore/Package.swift",
            "Packages/LocalASR/Package.swift",
        ]

        // Exact written filename
        XCTAssertEqual(
            RepoAtFileFormatter.format("Open RepoContextScanner.swift and check it.", filePaths: paths),
            "Open @Packages/DictationCore/Sources/DictationCore/RepoContextScanner.swift and check it."
        )

        // Spoken dot form
        XCTAssertEqual(
            RepoAtFileFormatter.format("Look at app state dot swift please.", filePaths: paths),
            "Look at @apps/macos/OpenRamble/AppState.swift please."
        )

        // Ambiguous basename left untouched
        XCTAssertEqual(
            RepoAtFileFormatter.format("Update Package.swift right away.", filePaths: paths),
            "Update Package.swift right away."
        )

        // Disambiguated suffix resolves cleanly
        XCTAssertEqual(
            RepoAtFileFormatter.format("Update LocalASR/Package.swift right away.", filePaths: paths),
            "Update @Packages/LocalASR/Package.swift right away."
        )

        // Already @-prefixed path is not double-prefixed
        XCTAssertEqual(
            RepoAtFileFormatter.format("Check @apps/macos/OpenRamble/AppState.swift now.", filePaths: paths),
            "Check @apps/macos/OpenRamble/AppState.swift now."
        )
    }

    func testSpokenShellIdiomsNormalizesInTerminalAndIDEModeOnly() {
        XCTAssertEqual(
            SpokenShellIdioms.normalize("git push force", category: .terminal),
            "git push --force"
        )
        XCTAssertEqual(
            SpokenShellIdioms.normalize("git push force with lease", category: .codeEditor),
            "git push --force-with-lease"
        )
        XCTAssertEqual(
            SpokenShellIdioms.normalize("swift build dash dash warnings as errors", category: .terminal),
            "swift build --warnings-as-errors"
        )
        XCTAssertEqual(
            SpokenShellIdioms.normalize("git commit amend dash dash no edit", category: .terminal),
            "git commit --amend --no-edit"
        )
        XCTAssertEqual(
            SpokenShellIdioms.normalize("cargo test dash dash release", category: .terminal),
            "cargo test --release"
        )
        // Prose apps (Notes/Mail/Messaging) must stay untouched!
        XCTAssertEqual(
            SpokenShellIdioms.normalize("git push force", category: .notes),
            "git push force"
        )
        XCTAssertEqual(
            SpokenShellIdioms.normalize("Tell them dash dash please", category: .messaging),
            "Tell them dash dash please"
        )
    }

    #if os(macOS)
    func testLocalDirectoryScannerReadsGitBranchDocsAndRespectsMaxFiles() throws {
        let tempRepo = FileManager.default.temporaryDirectory
            .appending(path: "openramble-repo-scan-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: tempRepo) }

        try FileManager.default.createDirectory(at: tempRepo.appending(path: ".git"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: tempRepo.appending(path: ".github"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: tempRepo.appending(path: "Sources/Core"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: tempRepo.appending(path: ".build/debug"), withIntermediateDirectories: true)

        try Data("ref: refs/heads/feat/voice-lock-shield\n".utf8)
            .write(to: tempRepo.appending(path: ".git/HEAD"))
        try Data("- OpenRamble\n- VoiceLockGate\n".utf8)
            .write(to: tempRepo.appending(path: ".github/dictation.md"))
        try Data("Check `AudioRoutingPolicy` and `pre_roll_ring`.\n".utf8)
            .write(to: tempRepo.appending(path: "CLAUDE.md"))
        try Data("struct Foo {}".utf8)
            .write(to: tempRepo.appending(path: "Sources/Core/AudioRoutingPolicy.swift"))
        try Data("ignored build artifact".utf8)
            .write(to: tempRepo.appending(path: ".build/debug/BuildArtifact.swift"))

        let foundRoot = RepoContextScanner.findRepositoryRoot(startingAt: tempRepo.appending(path: "Sources/Core"))
        XCTAssertEqual(foundRoot?.standardizedFileURL, tempRepo.standardizedFileURL)

        let snapshot = RepoContextScanner.scan(repositoryRoot: tempRepo, maxFiles: 100)
        XCTAssertEqual(snapshot.branchName, "feat/voice-lock-shield")
        XCTAssertTrue(snapshot.relativeFilePaths.contains("Sources/Core/AudioRoutingPolicy.swift"))
        XCTAssertFalse(snapshot.relativeFilePaths.contains(where: { $0.contains(".build/") }))
        XCTAssertTrue(snapshot.glossaryTerms.contains("OpenRamble"))
        XCTAssertTrue(snapshot.symbols.contains("AudioRoutingPolicy"))
        XCTAssertTrue(snapshot.symbols.contains("pre_roll_ring"))
    }
    #endif
}
