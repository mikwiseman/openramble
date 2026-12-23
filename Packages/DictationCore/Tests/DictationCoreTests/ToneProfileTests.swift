import XCTest
@testable import DictationCore

final class ToneProfileTests: XCTestCase {
    func testBuiltInBundleIDDefaultsAndGlobalFallback() {
        let policy = ToneProfilePolicy()

        func target(_ bundleID: String, name: String? = nil) -> TargetApplication {
            TargetApplication(bundleIdentifier: bundleID, processIdentifier: 1, localizedName: name)
        }

        // Chat / social -> Casual
        XCTAssertEqual(policy.profile(for: target("com.apple.MobileSMS", name: "Messages")), .casual)
        XCTAssertEqual(policy.profile(for: target("ru.keepcoder.Telegram", name: "Telegram")), .casual)
        XCTAssertEqual(policy.profile(for: target("net.whatsapp.WhatsApp", name: "WhatsApp")), .casual)
        XCTAssertEqual(policy.profile(for: target("com.twitter.twitter-mac", name: "X")), .casual)
        XCTAssertEqual(policy.profile(for: target("com.atebits.Tweetie2", name: "X")), .casual)
        XCTAssertEqual(policy.profile(for: target("com.tinyspeck.slackmacgap", name: "Slack")), .casual)
        XCTAssertEqual(policy.profile(for: target("com.hnc.discord", name: "Discord")), .casual)

        // Mail / Notes / Docs / Notion -> Prose
        XCTAssertEqual(policy.profile(for: target("com.apple.mail", name: "Mail")), .prose)
        XCTAssertEqual(policy.profile(for: target("com.apple.Notes", name: "Notes")), .prose)
        XCTAssertEqual(policy.profile(for: target("notion.id", name: "Notion")), .prose)
        XCTAssertEqual(policy.profile(for: target("com.microsoft.Word", name: "Word")), .prose)
        XCTAssertEqual(policy.profile(for: target("com.apple.iWork.Pages", name: "Pages")), .prose)

        // Terminals / IDEs -> Code / Terminal
        XCTAssertEqual(policy.profile(for: target("com.apple.Terminal", name: "Terminal")), .codeTerminal)
        XCTAssertEqual(policy.profile(for: target("com.mitchellh.ghostty", name: "Ghostty")), .codeTerminal)
        XCTAssertEqual(policy.profile(for: target("dev.warp.Warp-Stable", name: "Warp")), .codeTerminal)
        XCTAssertEqual(policy.profile(for: target("com.googlecode.iterm2", name: "iTerm2")), .codeTerminal)
        XCTAssertEqual(policy.profile(for: target("com.todesktop.230313mzl4w4u92", name: "Cursor")), .codeTerminal)
        XCTAssertEqual(policy.profile(for: target("com.microsoft.VSCode", name: "Code")), .codeTerminal)
        XCTAssertEqual(policy.profile(for: target("com.apple.dt.Xcode", name: "Xcode")), .codeTerminal)

        // Unknown -> global fallback (defaults to .codeTerminal, customizable)
        XCTAssertEqual(policy.profile(for: target("com.example.unknown")), .codeTerminal)
        XCTAssertEqual(policy.profile(for: nil), .codeTerminal)

        let proseFallback = ToneProfilePolicy(fallback: .prose)
        XCTAssertEqual(proseFallback.profile(for: target("com.example.unknown")), .prose)
        XCTAssertEqual(proseFallback.profile(for: nil), .prose)
    }

    /// Telegram has two apps for the Mac, and the second one has two names of
    /// its own: one from telegram.org, one from the App Store.
    func testEveryChatAppWritesLikeAChat() {
        let policy = ToneProfilePolicy()
        for bundleID in [
            "com.tdesktop.Telegram",
            "org.telegram.desktop",
            "org.whispersystems.signal-desktop",
            "com.viber.osx",
        ] {
            let target = TargetApplication(bundleIdentifier: bundleID, processIdentifier: 1, localizedName: nil)
            XCTAssertEqual(policy.profile(for: target), .casual, bundleID)
        }
        XCTAssertEqual(ToneFormatter.apply("Привет, как дела.", profile: .casual), "Привет, как дела")
    }

    func testPerAppOverrideBeatsDefaultAndFallback() {
        let policy = ToneProfilePolicy(
            overrides: [
                "com.apple.mail": .casual,
                "com.apple.terminal": .literal,
                "com.example.custom": .prose,
            ],
            fallback: .codeTerminal
        )

        func target(_ bundleID: String) -> TargetApplication {
            TargetApplication(bundleIdentifier: bundleID, processIdentifier: 1, localizedName: nil)
        }

        XCTAssertEqual(policy.profile(for: target("com.apple.Mail")), .casual)
        XCTAssertEqual(policy.profile(for: target("com.apple.Terminal")), .literal)
        XCTAssertEqual(policy.profile(for: target("com.example.custom")), .prose)
    }

    /// A message in a chat reads the way it was said, with its capitals. Only
    /// the full stop at its end goes, because nobody types one there.
    func testCasualKeepsCapitalsAndDropsTheLastFullStop() {
        let pipeline = TextPipeline(
            replacements: [DictionaryReplacement(spoken: "open ramble", written: "OpenRamble")],
            mode: .prose,
            toneProfile: .casual
        )

        XCTAssertEqual(pipeline.run("Hey there.").output.text, "Hey there")
        XCTAssertEqual(pipeline.run("What do you think?").output.text, "What do you think?")
        XCTAssertEqual(pipeline.run("Ship it now!").output.text, "Ship it now!")
        XCTAssertEqual(pipeline.run("Open ramble works on iOS.").output.text, "OpenRamble works on iOS")
        XCTAssertEqual(pipeline.run("Mik is coming. Can we meet on Monday?").output.text, "Mik is coming. Can we meet on Monday?")
        XCTAssertEqual(pipeline.run("Sure, wait...").output.text, "Sure, wait...")
        XCTAssertEqual(pipeline.run("Привет, как дела.").output.text, "Привет, как дела")
        XCTAssertEqual(pipeline.run("Поговорим с Alex. Запусти API.").output.text, "Поговорим с Alex. Запусти API")
    }

    /// The recognizer sometimes writes a whole take without one capital.
    func testCasualCapitalizesWhatTheRecognizerLeftSmall() {
        let pipeline = TextPipeline(mode: .prose, toneProfile: .casual)
        XCTAssertEqual(pipeline.run("привет. скинул презентацию").output.text, "Привет. Скинул презентацию")
        XCTAssertEqual(pipeline.run("just to clarify, i think so").output.text, "Just to clarify, I think so")
    }

    /// Wherever the words go by themselves, they begin with a capital letter.
    func testNoAppGetsASmallFirstLetterByItself() {
        for category in ApplicationCategory.allCases {
            let profile = ToneProfile.defaultProfile(for: category)
            let pipeline = TextPipeline(mode: category.defaultMode, toneProfile: profile)
            XCTAssertEqual(pipeline.run("Hello there").output.text, "Hello there", "\(category)")
            XCTAssertEqual(pipeline.run("hello there").output.text, "Hello there", "\(category)")
        }
    }

    func testProsePreservesStandardCapitalizationAndParagraphs() {
        let pipeline = TextPipeline(mode: .prose, toneProfile: .prose)
        let input = "first sentence.\u{2029}second sentence."
        XCTAssertEqual(pipeline.run(input).output.text, "First sentence.\n\nSecond sentence.")
    }

    func testAShortenedWordDoesNotEndASentence() {
        let prose = TextPipeline(mode: .prose, toneProfile: .prose)
        XCTAssertEqual(prose.run("Хлеб, сыр и т. д. потом домой.").output.text, "Хлеб, сыр и т. д. потом домой.")
        XCTAssertEqual(prose.run("Bring apples etc. and call Dr. Smith.").output.text, "Bring apples etc. and call Dr. Smith.")
        // The one-letter words that are whole words do end one.
        XCTAssertEqual(prose.run("Это сделал я. потом ушёл.").output.text, "Это сделал я. Потом ушёл.")
        XCTAssertEqual(prose.run("So do I. we agree.").output.text, "So do I. We agree.")

        // On its own: the pipeline joins a stop before a small word (`FalseStops`).
        XCTAssertEqual(ToneFormatter.apply("Call Dr. Smith. we can go.", profile: .casual), "Call Dr. Smith. We can go")
    }

    func testCodeTerminalProducesSingleLineWithoutTrailingPunctuation() {
        let pipeline = TextPipeline(mode: .verbatim, toneProfile: .codeTerminal)
        XCTAssertEqual(pipeline.run("git status.").output.text, "Git status")
        XCTAssertEqual(pipeline.run("run tests.\u{2029}then build.").output.text, "Run tests. then build")
        XCTAssertEqual(pipeline.run("check ./scripts/check.sh.").output.text, "Check ./scripts/check.sh")
        XCTAssertEqual(pipeline.run("echo hello;").output.text, "Echo hello")
        XCTAssertEqual(pipeline.run("is this broken?").output.text, "Is this broken?")
        XCTAssertEqual(pipeline.run("wait...").output.text, "Wait...")
        XCTAssertEqual(pipeline.run("first line\n\nsecond line.").output.text, "First line second line")
        XCTAssertEqual(pipeline.run("npm test, --watch").output.text, "Npm test, --watch")
    }

    func testLiteralReturnsRawTranscriptUnchanged() {
        let pipeline = TextPipeline(
            replacements: [DictionaryReplacement(spoken: "open ramble", written: "OpenRamble")],
            allowPressReturnCommand: true,
            mode: .prose,
            toneProfile: .literal
        )
        let raw = "um so open ramble, uh send it."
        let run = pipeline.run(raw)
        XCTAssertEqual(run.output.text, raw)
        XCTAssertNil(run.output.command)
        XCTAssertEqual(pipeline.run("one\u{2029}two").output.text, "one two")
    }

    func testLegacyNilToneProfileIsUnchanged() {
        let pipeline = TextPipeline(mode: .verbatim)
        XCTAssertEqual(pipeline.run("git status.").output.text, "Git status.")
    }
}
