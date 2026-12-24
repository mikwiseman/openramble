import XCTest
@testable import DictationCore

final class ContextGateAndPackTests: XCTestCase {
    private static let packContext = DictationContext(useBuiltInPack: true)

    // MARK: - Pack integrity

    func testBuiltInDevPackLoadsOver3000TermsWithRuAndCollisionGuards() {
        let pack = DevTermPack.shared
        XCTAssertGreaterThanOrEqual(pack.entries.count, 3000)
        XCTAssertGreaterThanOrEqual(pack.entries.filter { !$0.ruSpoken.isEmpty }.count, 1000)
        XCTAssertGreaterThanOrEqual(pack.acousticBoostTerms.count, 100)
        XCTAssertTrue(pack.commonWords.contains("queen"))
        XCTAssertTrue(pack.commonWords.contains("codecs"))
        XCTAssertTrue(pack.commonWords.contains("test flight"))
        XCTAssertTrue(pack.commonWords.contains("11 labs"))
        XCTAssertTrue(pack.commonWords.contains("куда"))
        XCTAssertTrue(pack.commonWords.contains("питон"))
        // Colliding terms must not enter the always-on acoustic boost list.
        XCTAssertFalse(pack.acousticBoostTerms.contains("Claude"))
        XCTAssertFalse(pack.acousticBoostTerms.contains("Cursor"))
        XCTAssertFalse(pack.acousticBoostTerms.contains("Rust"))
        XCTAssertTrue(pack.acousticBoostTerms.contains("Qwen"))
        XCTAssertTrue(pack.acousticBoostTerms.contains("Antigravity"))
    }

    func testEnglishPhoneticGroupsRealSoundAlikesAndSeparatesTraps() {
        XCTAssertEqual(EnglishPhonetic.key(of: "Qwen"), "KWN")
        XCTAssertEqual(EnglishPhonetic.key(of: "Quen"), "KWN")
        XCTAssertEqual(EnglishPhonetic.key(of: "Kwen"), "KWN")
        XCTAssertEqual(EnglishPhonetic.key(of: "Quinn"), "KWN")
        XCTAssertEqual(EnglishPhonetic.key(of: "Gwen"), "KWN")
        XCTAssertEqual(EnglishPhonetic.key(of: "Queen"), "KWN")
        XCTAssertEqual(EnglishPhonetic.key(of: "Codex"), "KDKS")
        XCTAssertEqual(EnglishPhonetic.key(of: "codecs"), "KDKS")
        XCTAssertEqual(EnglishPhonetic.key(of: "Claude"), "KLD")
        XCTAssertEqual(EnglishPhonetic.key(of: "clawed"), "KLD")
        XCTAssertEqual(EnglishPhonetic.key(of: "Open Rambale"), EnglishPhonetic.key(of: "OpenRamble"))
        XCTAssertNotEqual(EnglishPhonetic.key(of: "opposed"), EnglishPhonetic.key(of: "Opus"))
    }

    // MARK: - Context-gated English & Russian rewrites

    func testRealWorldSoundAlikesRewriteWithTechnicalContext() {
        let pipeline = TextPipeline(context: Self.packContext)

        let cases: [(String, String)] = [
            ("I tested Quen 3 on this task and it was fast.", "I tested Qwen 3 on this task and it was fast."),
            ("I tested Quint3 on this task and it was fast.", "I tested Qwen 3 on this task and it was fast."),
            ("I tested Gwen 3 on this task and it was fast.", "I tested Qwen 3 on this task and it was fast."),
            ("Compare Gemini with Quinn and Claude.", "Compare Gemini with Qwen and Claude."),
            ("Compare Gemini with Queen and Claude.", "Compare Gemini with Qwen and Claude."),
            ("Ask cloud code to fix the failing test.", "Ask Claude Code to fix the failing test."),
            ("Ask clone code to fix the failing test.", "Ask Claude Code to fix the failing test."),
            ("Add closed code to fix the failure test.", "Add Claude Code to fix the failure test."),
            ("The codecs agent wrote this function.", "The Codex agent wrote this function."),
            ("The codex agent wrote this function.", "The Codex agent wrote this function."),
            ("We launch on product hand next Tuesday.", "We launch on Product Hunt next Tuesday."),
            ("We launch on product on next Tuesday.", "We launch on Product Hunt next Tuesday."),
            ("Upload the new build to test flight.", "Upload the new build to TestFlight."),
            ("Upload the new build to test fly it.", "Upload the new build to TestFlight."),
            ("The voice was made with 11 labs.", "The voice was made with ElevenLabs."),
            ("Put the weights on hugging face under an open license.", "Put the weights on Hugging Face under an open license."),
            ("Put the weights on hooking face under an open license.", "Put the weights on Hugging Face under an open license."),
            ("OpenRamble types what I say into cursor.", "OpenRamble types what I say into Cursor."),
            ("Open Rambale types what I say into Cursor.", "OpenRamble types what I say into Cursor."),
            ("Compare Paraclet with Whisper on the same clips.", "Compare Parakeet with Whisper on the same clips."),
            ("Compare Parake with Whisper on the same clips.", "Compare Parakeet with Whisper on the same clips."),
            ("Rent one more machine on hyperstactonite.", "Rent one more machine on Hyperstack."),
            ("We rewrote the parser in rust using cargo.", "We rewrote the parser in Rust using cargo."),
            ("Build the iOS app in swift with Xcode.", "Build the iOS app in Swift with Xcode."),
            ("Запусти квен и дипсик локально.", "Запусти Qwen и DeepSeek локально."),
            ("Напиши скрипт на питоне для FastAPI.", "Напиши скрипт на Python для FastAPI."),
            ("Запусти PyTorch на куда с GPU.", "Запусти PyTorch на CUDA с GPU."),
        ]

        for (input, expected) in cases {
            XCTAssertEqual(pipeline.process(input).text, expected, "input: \(input)")
        }
    }

    func testFieldTermsRecentTermsAndAppCategoryEvidence() {
        // Active field term rescues sound-alike even in a short utterance.
        let withField = TextPipeline(
            context: DictationContext(fieldTerms: ["Qwen"], useBuiltInPack: true)
        )
        XCTAssertEqual(withField.process("Try Queen next.").text, "Try Qwen next.")

        // Custom user term not in dev-pack rescued phonetically when on screen.
        let customField = TextPipeline(
            context: DictationContext(fieldTerms: ["ZedGraph"])
        )
        XCTAssertEqual(customField.process("Open Zed Graf now.").text, "Open ZedGraph now.")

        // Recent confirmed term unlocks colliding sound-alike.
        let withRecent = TextPipeline(
            context: DictationContext(recentTerms: ["Codex"], useBuiltInPack: true)
        )
        XCTAssertEqual(withRecent.process("Ask codecs.").text, "Ask Codex.")

        // App category alone (+1) does NOT flip ordinary colliding words without lexical evidence.
        let editorOnly = TextPipeline(
            context: DictationContext(appCategory: .codeEditor, useBuiltInPack: true)
        )
        XCTAssertEqual(editorOnly.process("Move the cursor to the left.").text, "Move the cursor to the left.")
        XCTAssertEqual(editorOnly.process("The Queen visited the city on Tuesday.").text, "The Queen visited the city on Tuesday.")

        // PromptModePolicy maps AI chat apps to .aiChat and editors/terminals cleanly.
        XCTAssertEqual(
            PromptModePolicy.contextCategory(for: TargetApplication(bundleIdentifier: "com.anthropic.claudefordesktop", processIdentifier: 1, localizedName: "Claude")),
            .aiChat
        )
        XCTAssertEqual(
            PromptModePolicy.contextCategory(for: TargetApplication(bundleIdentifier: "com.microsoft.VSCode", processIdentifier: 2, localizedName: "Code")),
            .codeEditor
        )
        XCTAssertEqual(
            PromptModePolicy.contextCategory(for: TargetApplication(bundleIdentifier: "com.apple.Terminal", processIdentifier: 3, localizedName: "Terminal")),
            .terminal
        )
    }

    // MARK: - Zero false flips on traps and ordinary speech

    func testOrdinarySentencesAndTrapsStayCompletelyUntouchedWithBuiltInPack() {
        let on = TextPipeline(context: Self.packContext)
        let off = TextPipeline(phoneticMatching: false)

        let ordinarySentences = [
            // All 6 probe traps
            "The Queen visited the city on Tuesday.",
            "The cloud covered the whole sky by noon.",
            "Old video codecs waste a lot of space.",
            "She opposed agents of change all her life.",
            "The first test flight lasted nine minutes.",
            "He gave me a hand with the product.",
            // Everyday colliding phrases
            "Move the cursor to the left.",
            "The iron gate had rust on it.",
            "She made a swift recovery.",
            "There are eleven labs in the science wing.",
            "We counted 11 labs on that floor of the hospital.",
            "I need more face time with my daughter this week.",
            "At that power point the cable was loose.",
            "They planned an air drop of food over the valley.",
            "Leave the keys in the drop box by the door.",
            "Did you tube down the river last summer?",
            "The two rooms are linked in a strange way.",
            "I want to get her a present for Friday.",
            "Give me one plus the two you owe me.",
            "If you type less you will think more.",
            "We stopped mid journey to eat by the lake.",
            "A cloud flare lit the whole sky for a second.",
            "The sound cloud of the organ filled the church.",
            "The red mad robot scared the children at the fair.",
            "She is a famous playwright from London.",
            "He sent a telegram from Paris.",
            // Developer prose containing ordinary English words
            "Push the change to the branch and open a pull request when the build is green.",
            "After the review we will merge it and cut a release on Monday.",
            "The deploy failed in staging, so do not touch production yet.",
            "Add an endpoint to the API and keep the old one for a while.",
            "The model is small enough to run on a phone without a network.",
            "Write a short test first, then make it pass, then clean up.",
            "I want the page to be simple, with one idea and a lot of space.",
            "The backend is fine, the problem is in the frontend cache.",
            "We had two people on call, and neither of them saw the alert.",
            "Deploy the agent to the cloud server tonight.",
            // Ordinary Russian traps
            "Куда ты идёшь сегодня вечером?",
            "У меня дома живёт питон.",
            "К нам завтра придут гости.",
            "Королева приехала в центр города.",
        ]

        for sentence in ordinarySentences {
            XCTAssertEqual(on.process(sentence).text, off.process(sentence).text, "false flip on: \(sentence)")
        }
    }

    func testAnOrdinaryEnglishWordIsNotTheNameItSoundsLike() {
        let names = ["OpenAI", "Klaus", "CORS", "Mondi"]
        let pipeline = TextPipeline(
            replacements: names.map { DictionaryReplacement(spoken: $0, written: $0) },
            context: DictationContext(fieldTerms: names, useBuiltInPack: true)
        )
        for ordinary in ["Please open the door.", "Take the course with the class.", "I don't mind."] {
            XCTAssertEqual(pipeline.process(ordinary).text, ordinary)
        }
        XCTAssertEqual(pipeline.process("Ask mondee about it.").text, "Ask Mondi about it.")
    }

    func testProtectedSpansAreNeverRewrittenByContextResolver() {
        let pipeline = TextPipeline(context: DictationContext(fieldTerms: ["Qwen"], useBuiltInPack: true))
        XCTAssertEqual(pipeline.process("Check `queen` in /tmp/codecs/file.txt.").text, "Check `queen` in /tmp/codecs/file.txt.")
    }

    // MARK: - Short-name safety rule & acoustic span verification

    func testShortNameSafetyRuleRequiresSecondSignForPlainThreeOrFourLetterNames() {
        for name in ["Qwen", "Rust", "Vite", "Deno", "CUDA", "LLVM"] {
            XCTAssertTrue(ContextTermResolver.requiresSecondSignForShortName(name), "\(name) must require second sign")
        }
        for exempt in ["iOS", "macOS", "gRPC", "OpenAI", "GPT4", "Q4", "Claude", "Codex", "Swift"] {
            XCTAssertFalse(ContextTermResolver.requiresSecondSignForShortName(exempt), "\(exempt) must not trigger 3-4 letter rule")
        }

        // Without any second sign, bare 3-4 letter names stay untouched.
        let general = TextPipeline(context: Self.packContext)
        XCTAssertEqual(general.process("Use cuda for the project.").text, "Use cuda for the project.")
        XCTAssertEqual(general.process("Run groq for the task.").text, "Run groq for the task.")
        XCTAssertEqual(general.process("Try tmux later.").text, "Try tmux later.")

        // With a second sign (screen term, code editor app category, or lexical technical anchor), they rewrite.
        let withScreen = TextPipeline(context: DictationContext(fieldTerms: ["CUDA"], useBuiltInPack: true))
        XCTAssertEqual(withScreen.process("Use cuda for the project.").text, "Use CUDA for the project.")

        let inEditor = TextPipeline(context: DictationContext(appCategory: .codeEditor, useBuiltInPack: true))
        XCTAssertEqual(inEditor.process("Use cuda for the project.").text, "Use CUDA for the project.")

        XCTAssertEqual(
            general.process("Use cuda on the GPU.").text,
            "Use CUDA on the GPU."
        )
    }

    func testAcousticVerificationAcceptsWithinMarginRejectsOutsideAndSkipsCaseOnly() {
        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            var calls = 0
            func inc() { lock.withLock { calls += 1 } }
        }

        let withField = TextPipeline(context: DictationContext(fieldTerms: ["Qwen"], useBuiltInPack: true))
        let timed = [
            TimedWordSpan(text: "Try", startMs: 0, endMs: 180),
            TimedWordSpan(text: "Queen", startMs: 200, endMs: 620),
            TimedWordSpan(text: "next.", startMs: 640, endMs: 920),
        ]

        // Within same-script margin (-2.4 >= -1.2 - 2.8): accepted.
        let accepted = withField.process(
            "Try Queen next.",
            timedWords: timed,
            scoreSpan: { text, startMs, endMs in
                XCTAssertEqual(startMs, 200)
                XCTAssertEqual(endMs, 620)
                return text == "Qwen" ? -2.4 : -1.2
            }
        )
        XCTAssertEqual(accepted.text, "Try Qwen next.")

        // Outside same-script margin (-5.2 < -0.8 - 2.8): rejected even with brand name on screen.
        let rejected = withField.process(
            "Try Queen next.",
            timedWords: timed,
            scoreSpan: { text, _, _ in text == "Qwen" ? -5.2 : -0.8 }
        )
        XCTAssertEqual(rejected.text, "Try Queen next.")

        // Unavailable scorer (nil): falls back deterministically to text-only Stage 4.6.
        let fallback = withField.process(
            "Try Queen next.",
            timedWords: timed,
            scoreSpan: { _, _, _ in nil }
        )
        XCTAssertEqual(fallback.text, "Try Qwen next.")

        // Pure case-only rewrite does not invoke the acoustic scorer.
        let caseCounter = Counter()
        let general = TextPipeline(context: Self.packContext)
        let rustWords = [
            TimedWordSpan(text: "We", startMs: 0, endMs: 100),
            TimedWordSpan(text: "rewrote", startMs: 110, endMs: 300),
            TimedWordSpan(text: "the", startMs: 310, endMs: 380),
            TimedWordSpan(text: "parser", startMs: 390, endMs: 600),
            TimedWordSpan(text: "in", startMs: 610, endMs: 690),
            TimedWordSpan(text: "rust", startMs: 700, endMs: 950),
            TimedWordSpan(text: "using", startMs: 960, endMs: 1150),
            TimedWordSpan(text: "cargo.", startMs: 1160, endMs: 1450),
        ]
        let rustOut = general.process(
            "We rewrote the parser in rust using cargo.",
            timedWords: rustWords,
            scoreSpan: { _, _, _ in
                caseCounter.inc()
                return -10.0
            }
        )
        XCTAssertEqual(rustOut.text, "We rewrote the parser in Rust using cargo.")
        XCTAssertEqual(caseCounter.calls, 0)
    }

    func testAcousticVerificationCrossScriptMarginNameSpellingAndPerTakeCap() {
        // Cross-script Cyrillic -> Latin uses the wider 5.0 margin.
        let general = TextPipeline(context: Self.packContext)
        let ruWords = [
            TimedWordSpan(text: "Запусти", startMs: 0, endMs: 400),
            TimedWordSpan(text: "квен", startMs: 420, endMs: 780),
            TimedWordSpan(text: "и", startMs: 800, endMs: 860),
            TimedWordSpan(text: "дипсик", startMs: 880, endMs: 1300),
            TimedWordSpan(text: "локально.", startMs: 1320, endMs: 1800),
        ]
        let ruAccept = general.process(
            "Запусти квен и дипсик локально.",
            timedWords: ruWords,
            scoreSpan: { text, _, _ in
                if text == "Qwen" || text == "DeepSeek" { return -4.6 }
                return -1.0
            }
        )
        XCTAssertEqual(ruAccept.text, "Запусти Qwen и DeepSeek локально.")

        let ruReject = general.process(
            "Запусти квен и дипсик локально.",
            timedWords: ruWords,
            scoreSpan: { text, _, _ in
                if text == "Qwen" || text == "DeepSeek" { return -7.5 }
                return -1.0
            }
        )
        XCTAssertEqual(ruReject.text, "Запусти квен и дипсик локально.")

        // Stage 4.5 NameSpelling shares the acoustic verifier.
        let taught = TextPipeline(
            replacements: [
                DictionaryReplacement(spoken: "Xcode", written: "Xcode"),
                DictionaryReplacement(spoken: "TestFlight", written: "TestFlight"),
            ]
        )
        let tfWords = [
            TimedWordSpan(text: "Upload", startMs: 0, endMs: 250),
            TimedWordSpan(text: "Xcode", startMs: 260, endMs: 500),
            TimedWordSpan(text: "to", startMs: 510, endMs: 600),
            TimedWordSpan(text: "test", startMs: 620, endMs: 850),
            TimedWordSpan(text: "flight.", startMs: 860, endMs: 1150),
        ]
        let tfReject = taught.process(
            "Upload Xcode to test flight.",
            timedWords: tfWords,
            scoreSpan: { text, _, _ in text == "TestFlight" ? -4.5 : -0.7 }
        )
        XCTAssertEqual(tfReject.text, "Upload Xcode to test flight.")

        let tfAccept = taught.process(
            "Upload Xcode to test flight.",
            timedWords: tfWords,
            scoreSpan: { text, _, _ in text == "TestFlight" ? -1.4 : -0.7 }
        )
        XCTAssertEqual(tfAccept.text, "Upload Xcode to TestFlight.")

        // Per-take budget caps acoustic candidate checks at maxChecksPerTake (8).
        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            var calls = 0
            func inc() { lock.withLock { calls += 1 } }
        }
        let counter = Counter()
        let manyWords = (0..<12).map { i in
            TimedWordSpan(text: "Quen", startMs: Int64(i * 400), endMs: Int64(i * 400 + 300))
        }
        let input = Array(repeating: "Quen", count: 12).joined(separator: " ") + "."
        let capped = TextPipeline(context: DictationContext(fieldTerms: ["Qwen"], useBuiltInPack: true))
        _ = capped.process(
            input,
            timedWords: manyWords,
            scoreSpan: { text, _, _ in
                counter.inc()
                return text == "Qwen" ? -1.5 : -1.0
            }
        )
        XCTAssertEqual(counter.calls, AcousticVerificationConfig.defaultMaxChecksPerTake * 2)
    }
}
