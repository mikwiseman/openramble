import XCTest
@testable import DictationCore

/// Mode by recipient application.
final class PromptModeTests: XCTestCase {
    private func target(_ bundleIdentifier: String?, name: String? = nil) -> TargetApplication {
        TargetApplication(
            bundleIdentifier: bundleIdentifier,
            processIdentifier: 42,
            localizedName: name
        )
    }

    // MARK: - Categories

    // MARK: - Default

    /// **Unfamiliar application - verbatim.**
    ///
    /// An error in this direction will leave an extra word. Error in another quietly
    /// will rewrite the command in the terminal, which we simply did not recognize.
    func testUnknownApplicationDefaultsToVerbatim() {
        let policy = PromptModePolicy()
        XCTAssertEqual(policy.mode(for: target("com.example.something")), .verbatim)
        XCTAssertEqual(policy.mode(for: target(nil)), .verbatim)
        XCTAssertEqual(policy.mode(for: nil), .verbatim)
    }

    // MARK: - Precedent

    func testUserOverrideBeatsTheMap() {
        let policy = PromptModePolicy(overrides: ["com.apple.terminal": .prose])
        XCTAssertEqual(
            policy.mode(for: target("com.apple.Terminal")), .prose,
            "\u{0432}\u{044B}\u{0431}\u{043E}\u{0440} \u{0447}\u{0435}\u{043B}\u{043E}\u{0432}\u{0435}\u{043A}\u{0430} \u{0433}\u{043B}\u{0430}\u{0432}\u{043D}\u{0435}\u{0435} \u{043D}\u{0430}\u{0448}\u{0435}\u{0439} \u{043A}\u{0430}\u{0440}\u{0442}\u{044B}"
        )
    }

    // MARK: - Name as a reserve attribute

    /// The name is the second attempt, not the first: the bundle id is stable, and the name
    /// localized and changed between versions.
    func testNameIsOnlyAFallback() {
        let policy = PromptModePolicy()
        XCTAssertEqual(
            policy.mode(for: target("com.unknown.thing", name: "Some Terminal")), .verbatim
        )
        // The familiar id decides for itself, no matter what is in the name.
        XCTAssertEqual(
            policy.mode(for: target("com.apple.Notes", name: "Terminal")), .prose,
            "bundle id \u{0437}\u{043D}\u{0430}\u{043A}\u{043E}\u{043C} — \u{0438}\u{043C}\u{044F} \u{043D}\u{0435} \u{0441}\u{043F}\u{0440}\u{0430}\u{0448}\u{0438}\u{0432}\u{0430}\u{0435}\u{043C}"
        )
    }

    // MARK: - Map
}
