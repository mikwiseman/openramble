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

    func testPinnedTargetAppRoutesBackgroundRamblesUntilUnpinnedOrExpired() {
        let t0 = Date(timeIntervalSince1970: 80_000)
        let pinned = PinnedTargetApp(
            bundleIdentifier: "com.anthropic.claudefordesktop",
            displayName: "Claude",
            processIdentifier: 555,
            pinnedAt: t0,
            expiresAt: t0.addingTimeInterval(300)
        )
        let router = BackgroundTargetRouter(pinnedTarget: pinned)
        let safari = TargetApplication(bundleIdentifier: "com.apple.Safari", processIdentifier: 999, localizedName: "Safari")

        // Active & running -> routes to pinned Claude even while browsing Safari!
        let activeRoute = router.resolveTarget(frontmost: safari, isPinnedAppRunning: true, now: t0.addingTimeInterval(60))
        XCTAssertTrue(activeRoute.usedPinnedTarget)
        XCTAssertEqual(activeRoute.target?.bundleIdentifier, "com.anthropic.claudefordesktop")
        XCTAssertEqual(activeRoute.target?.processIdentifier, 555)

        // Not running -> falls back safely to frontmost
        let notRunningRoute = router.resolveTarget(frontmost: safari, isPinnedAppRunning: false, now: t0.addingTimeInterval(60))
        XCTAssertFalse(notRunningRoute.usedPinnedTarget)
        XCTAssertEqual(notRunningRoute.target, safari)

        // Expired -> falls back safely to frontmost
        let expiredRoute = router.resolveTarget(frontmost: safari, isPinnedAppRunning: true, now: t0.addingTimeInterval(600))
        XCTAssertFalse(expiredRoute.usedPinnedTarget)
        XCTAssertEqual(expiredRoute.target, safari)
    }

    /// A pin has to name the app the way macOS does. The paste compares the
    /// id letter for letter, so a lower-cased one never matched Notes, and
    /// every take waited for a copy by hand.
    func testAPinKeepsTheAppsIdAsMacOSWritesIt() throws {
        let safari = TargetApplication(bundleIdentifier: "com.apple.Safari", processIdentifier: 999, localizedName: "Safari")
        let notes = TargetApplication(bundleIdentifier: "com.apple.Notes", processIdentifier: 42, localizedName: "Notes")
        let router = BackgroundTargetRouter(pinnedTarget: PinnedTargetApp(
            bundleIdentifier: "com.apple.Notes", displayName: "Notes", processIdentifier: 42
        ))
        XCTAssertEqual(router.resolveTarget(frontmost: safari, isPinnedAppRunning: true).target, notes)
        XCTAssertEqual(router.resolveTarget(frontmost: notes, isPinnedAppRunning: true).target, notes)

        // A pin saved in lower case still finds its app, and takes its real id.
        let saved = try JSONDecoder().decode(PinnedTargetApp.self, from: Data(
            #"{"bundleIdentifier":"com.apple.notes","displayName":"Notes","processIdentifier":7,"pinnedAt":0}"#.utf8
        ))
        XCTAssertTrue(saved.isApp("com.apple.Notes"))
        XCTAssertFalse(saved.isApp("com.apple.Safari"))
        XCTAssertFalse(saved.isApp(nil))
        let routed = BackgroundTargetRouter(pinnedTarget: saved).resolveTarget(frontmost: notes, isPinnedAppRunning: true)
        XCTAssertEqual(routed.target, notes, "the app in front is the pinned one, as it runs now")
        XCTAssertTrue(routed.usedPinnedTarget)
    }
}
