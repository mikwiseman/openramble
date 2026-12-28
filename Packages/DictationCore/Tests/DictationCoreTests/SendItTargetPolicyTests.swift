import XCTest
@testable import DictationCore

final class SendItTargetPolicyTests: XCTestCase {
    private let terminal = TargetApplication(bundleIdentifier: "com.apple.Terminal", processIdentifier: 101, localizedName: "Terminal")
    private let claude = TargetApplication(bundleIdentifier: "com.anthropic.claudefordesktop", processIdentifier: 202, localizedName: "Claude")
    private let chatgpt = TargetApplication(bundleIdentifier: "com.openai.chat", processIdentifier: 203, localizedName: "ChatGPT")
    private let cursor = TargetApplication(bundleIdentifier: "com.todesktop.230313mzl4w4u92", processIdentifier: 204, localizedName: "Cursor")
    private let slack = TargetApplication(bundleIdentifier: "com.tinyspeck.slackmacgap", processIdentifier: 205, localizedName: "Slack")
    private let telegram = TargetApplication(bundleIdentifier: "ru.keepcoder.telegram", processIdentifier: 206, localizedName: "Telegram")
    private let notes = TargetApplication(bundleIdentifier: "com.apple.Notes", processIdentifier: 207, localizedName: "Notes")

    func testCatalogCoversCoreAIIDEAndChatApps() {
        let catalogIDs = Set(SendItTargetPolicy.defaultOptInAppCatalog.map(\.bundleIdentifier))
        XCTAssertTrue(catalogIDs.contains("com.anthropic.claudefordesktop"))
        XCTAssertTrue(catalogIDs.contains("com.openai.chat"))
        XCTAssertTrue(catalogIDs.contains("com.todesktop.230313mzl4w4u92"))
        XCTAssertTrue(catalogIDs.contains("com.microsoft.vscode"))
        XCTAssertTrue(catalogIDs.contains("com.tinyspeck.slackmacgap"))
        XCTAssertTrue(catalogIDs.contains("ru.keepcoder.telegram"))
    }

    func testSendItFiresOnlyInEnabledAppsAndOnlyOnSentenceFinalCommands() {
        var policy = SendItTargetPolicy()
        // Terminals work by default; Claude/Slack/Telegram require opt-in
        XCTAssertTrue(policy.isEnabled(for: terminal))
        XCTAssertFalse(policy.isEnabled(for: claude))
        XCTAssertFalse(policy.isEnabled(for: slack))
        XCTAssertFalse(policy.isEnabled(for: telegram))

        let disabledDecision = policy.evaluate(text: "Summarize this diff. Send it.", target: claude)
        XCTAssertFalse(disabledDecision.shouldSubmit)
        XCTAssertEqual(disabledDecision.strippedText, "Summarize this diff. Send it.")

        // Opt in Claude, ChatGPT, Cursor, Slack, Telegram
        for app in [claude, chatgpt, cursor, slack, telegram] {
            policy.setEnabled(true, forBundleIdentifier: app.bundleIdentifier!)
            XCTAssertTrue(policy.isEnabled(for: app))
        }

        let enDecision = policy.evaluate(text: "Summarize this diff. Send it.", target: claude)
        XCTAssertTrue(enDecision.shouldSubmit)
        XCTAssertEqual(enDecision.strippedText, "Summarize this diff.")
        XCTAssertEqual(enDecision.submitKey, .returnKey)

        let ruDecision = policy.evaluate(text: "Встретимся в пять часов. Отправь.", target: telegram)
        XCTAssertTrue(ruDecision.shouldSubmit)
        XCTAssertEqual(ruDecision.strippedText, "Встретимся в пять часов.")

        let enterDecision = policy.evaluate(text: "Deploy now! Press enter.", target: cursor)
        XCTAssertTrue(enterDecision.shouldSubmit)
        XCTAssertEqual(enterDecision.strippedText, "Deploy now!")

        // Mid-sentence occurrences MUST NEVER fire!
        let midSentence = policy.evaluate(text: "Please send it to Anna tomorrow.", target: slack)
        XCTAssertFalse(midSentence.shouldSubmit)
        XCTAssertEqual(midSentence.strippedText, "Please send it to Anna tomorrow.")

        // Clause without preceding sentence end MUST NEVER fire!
        let midThought = policy.evaluate(text: "We should finish and then send it", target: slack)
        XCTAssertFalse(midThought.shouldSubmit)
        XCTAssertEqual(midThought.strippedText, "We should finish and then send it")

        // Standalone command MUST NEVER fire!
        let standalone = policy.evaluate(text: "Send it.", target: claude)
        XCTAssertFalse(standalone.shouldSubmit)
        XCTAssertEqual(standalone.strippedText, "Send it.")

        // Unenabled Notes app stays untouched
        let notesDecision = policy.evaluate(text: "Buy groceries. Send it.", target: notes)
        XCTAssertFalse(notesDecision.shouldSubmit)
    }

    /// The settings have one row, "Telegram Desktop". It counts for the app
    /// from telegram.org and for the one from the App Store.
    func testTelegramDesktopIsOneAppWhereverItCameFrom() {
        let downloaded = TargetApplication(bundleIdentifier: "com.tdesktop.Telegram", processIdentifier: 208, localizedName: "Telegram")
        let fromTheStore = TargetApplication(bundleIdentifier: "org.telegram.desktop", processIdentifier: 209, localizedName: "Telegram Lite")
        var policy = SendItTargetPolicy(customSubmitKeys: ["org.telegram.desktop": .commandReturn])
        XCTAssertFalse(policy.isEnabled(for: downloaded))

        policy.setEnabled(true, forBundleIdentifier: "org.telegram.desktop")
        for app in [downloaded, fromTheStore] {
            XCTAssertTrue(policy.isEnabled(for: app))
            XCTAssertEqual(policy.submitKey(for: app), .commandReturn)
        }
        XCTAssertFalse(policy.isEnabled(for: telegram))

        policy.setEnabled(false, forBundleIdentifier: "org.telegram.desktop")
        XCTAssertFalse(policy.isEnabled(for: downloaded))
    }

    func testTurningOffTerminalsKeepsPerAppChoicesAndVerbatimDraftNeverSubmits() throws {
        var policy = SendItTargetPolicy(
            enabledBundleIdentifiers: [claude.bundleIdentifier!],
            customSubmitKeys: [claude.bundleIdentifier!: .commandReturn],
            allowAllTerminals: true
        )
        XCTAssertTrue(policy.isEnabled(for: terminal))
        XCTAssertTrue(policy.isEnabled(for: claude))

        policy.allowAllTerminals = false
        XCTAssertFalse(policy.isEnabled(for: terminal))
        XCTAssertTrue(policy.isEnabled(for: claude))
        XCTAssertEqual(policy.submitKey(for: claude), .commandReturn)
        XCTAssertFalse(policy.evaluate(text: "Draft ready. Send it.", target: terminal).shouldSubmit)
        XCTAssertTrue(policy.evaluate(text: "Draft ready. Send it.", target: claude).shouldSubmit)

        // JSON round-trip preserves both the terminal opt-out and per-app choices.
        let encoded = try JSONEncoder().encode(policy)
        let decoded = try JSONDecoder().decode(SendItTargetPolicy.self, from: encoded)
        XCTAssertEqual(decoded, policy)

        // A verbatim draft must never submit even in an enabled app.
        let verbatim = policy.evaluate(
            text: "Repeat verbatim the following words. Draft ready. Send it.",
            target: claude
        )
        XCTAssertFalse(verbatim.shouldSubmit)
        XCTAssertEqual(verbatim.strippedText, "Repeat verbatim the following words. Draft ready. Send it.")
    }
}
