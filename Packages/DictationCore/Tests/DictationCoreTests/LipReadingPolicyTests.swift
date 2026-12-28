import XCTest
@testable import DictationCore

/// Pure policy tests for when lips are read and what happens in every other case.
final class LipReadingPolicyTests: XCTestCase {
    private let readyConfig = LipReadingPolicy.Configuration(
        isSwitchOn: true,
        developerModelPath: "/Users/dev/local/flare-lips-q8.gguf",
        isModelFilePresent: true,
        isPlatformSupported: true
    )

    // MARK: - Default off & hidden

    func testDefaultConfigurationIsOffAndNeverCaptures() {
        let off = LipReadingPolicy.Configuration.off
        XCTAssertFalse(off.isSwitchOn)
        XCTAssertNil(off.developerModelPath)
        XCTAssertFalse(off.isModelFilePresent)
        XCTAssertFalse(off.isPlatformSupported)
        XCTAssertEqual(LipReadingPolicy.shouldCapture(off), .skip(.platformUnsupported))
    }

    // MARK: - Local developer model path validation (never network)

    func testLocalModelPathAcceptsAbsoluteLocalAndRejectsNetworkOrRelative() {
        XCTAssertEqual(LipReadingPolicy.LocalModelPath("/opt/models/lips.gguf")?.path, "/opt/models/lips.gguf")
        XCTAssertEqual(LipReadingPolicy.LocalModelPath("  /tmp/lips.gguf \n")?.path, "/tmp/lips.gguf")

        let rejected: [String?] = [
            nil,
            "",
            "   ",
            "lips.gguf",
            "./lips.gguf",
            "~/lips.gguf",
            "https://huggingface.co/model.gguf",
            "http://example.com/lips.gguf",
            "file:///tmp/lips.gguf",
            "/tmp/../etc/passwd",
            "/tmp/a\0b.gguf",
            "/",
            "/tmp/",
        ]
        for raw in rejected {
            XCTAssertNil(LipReadingPolicy.LocalModelPath(raw), "should reject \(String(describing: raw))")
        }
    }

    // MARK: - Capture gate (camera light stays off unless configured)

    func testShouldCaptureRequiresPlatformSwitchLocalPathAndFile() {
        XCTAssertEqual(LipReadingPolicy.shouldCapture(readyConfig), .capture)

        XCTAssertEqual(
            LipReadingPolicy.shouldCapture(.init(
                isSwitchOn: true,
                developerModelPath: "/tmp/lips.gguf",
                isModelFilePresent: true,
                isPlatformSupported: false
            )),
            .skip(.platformUnsupported)
        )
        XCTAssertEqual(
            LipReadingPolicy.shouldCapture(.init(
                isSwitchOn: false,
                developerModelPath: "/tmp/lips.gguf",
                isModelFilePresent: true,
                isPlatformSupported: true
            )),
            .skip(.switchOff)
        )
        XCTAssertEqual(
            LipReadingPolicy.shouldCapture(.init(
                isSwitchOn: true,
                developerModelPath: nil,
                isModelFilePresent: true,
                isPlatformSupported: true
            )),
            .skip(.noDeveloperModelPath)
        )
        XCTAssertEqual(
            LipReadingPolicy.shouldCapture(.init(
                isSwitchOn: true,
                developerModelPath: "https://example.com/lips.gguf",
                isModelFilePresent: true,
                isPlatformSupported: true
            )),
            .skip(.invalidDeveloperModelPath)
        )
        XCTAssertEqual(
            LipReadingPolicy.shouldCapture(.init(
                isSwitchOn: true,
                developerModelPath: "/tmp/lips.gguf",
                isModelFilePresent: true,
                isPlatformSupported: true,
                isCameraBusyWithScreenRecording: true
            )),
            .skip(.cameraInUseByScreenRecording)
        )
        XCTAssertEqual(
            LipReadingPolicy.shouldRead(
                config: .init(
                    isSwitchOn: true,
                    developerModelPath: "/tmp/lips.gguf",
                    isModelFilePresent: true,
                    isPlatformSupported: true,
                    isCameraBusyWithScreenRecording: true
                ),
                acoustics: .loudRoom,
                isReaderReady: true,
                hasValidCrops: true,
                isLanguageSupported: true,
                todayText: "the bat sat"
            ),
            .keepToday(.cameraInUseByScreenRecording)
        )
        XCTAssertEqual(
            LipReadingPolicy.shouldCapture(.init(
                isSwitchOn: true,
                developerModelPath: "/tmp/missing.gguf",
                isModelFilePresent: false,
                isPlatformSupported: true
            )),
            .skip(.modelUnavailable)
        )
    }

    // MARK: - Read decision (loud room / whisper vs quiet / not ready)

    func testReadsOnlyInLoudRoomOrWhisperWhenEverythingIsReady() {
        let expectedPath = LipReadingPolicy.LocalModelPath("/Users/dev/local/flare-lips-q8.gguf")!

        XCTAssertEqual(
            LipReadingPolicy.shouldRead(
                config: readyConfig,
                acoustics: .loudRoom,
                isReaderReady: true,
                hasValidCrops: true,
                isLanguageSupported: true,
                todayText: "the bat sat"
            ),
            .read(modelPath: expectedPath, lipWeight: 0.7, wordBonus: 2.1, deadline: .milliseconds(1_000))
        )
        XCTAssertEqual(
            LipReadingPolicy.shouldRead(
                config: readyConfig,
                acoustics: .whisper,
                isReaderReady: true,
                hasValidCrops: true,
                isLanguageSupported: true,
                todayText: "the bat sat"
            ),
            .read(modelPath: expectedPath, lipWeight: 0.7, wordBonus: 2.1, deadline: .milliseconds(1_000))
        )
        XCTAssertEqual(
            LipReadingPolicy.shouldRead(
                config: readyConfig,
                acoustics: .silentMouthing,
                isReaderReady: true,
                hasValidCrops: true,
                isLanguageSupported: true,
                todayText: "the bat sat"
            ),
            .read(modelPath: expectedPath, lipWeight: 0.7, wordBonus: 2.1, deadline: .milliseconds(1_000))
        )
        XCTAssertTrue(LipReadingPolicy.AcousticCondition.silentMouthing.warrantsLips)
        XCTAssertFalse(LipReadingPolicy.AcousticCondition.speech.warrantsLips)
        XCTAssertEqual(
            LipReadingPolicy.shouldRead(
                config: readyConfig,
                acoustics: .speech,
                isReaderReady: true,
                hasValidCrops: true,
                isLanguageSupported: true,
                todayText: "the bat sat"
            ),
            .keepToday(.quietRoom)
        )
    }

    func testQuietAndUnknownRoomsKeepTodayText() {
        XCTAssertEqual(
            LipReadingPolicy.shouldRead(
                config: readyConfig,
                acoustics: .quiet,
                isReaderReady: true,
                hasValidCrops: true,
                isLanguageSupported: true,
                todayText: "the bat sat"
            ),
            .keepToday(.quietRoom)
        )
        XCTAssertEqual(
            LipReadingPolicy.shouldRead(
                config: readyConfig,
                acoustics: .unknown,
                isReaderReady: true,
                hasValidCrops: true,
                isLanguageSupported: true,
                todayText: "the bat sat"
            ),
            .keepToday(.acousticsUnknown)
        )
    }

    func testUnsupportedLanguageCyrillicUnreadyReaderOrMissingCropsKeepToday() {
        XCTAssertEqual(
            LipReadingPolicy.shouldRead(
                config: readyConfig,
                acoustics: .loudRoom,
                isReaderReady: true,
                hasValidCrops: true,
                isLanguageSupported: false,
                todayText: "the bat sat"
            ),
            .keepToday(.languageUnsupported)
        )
        // Any Cyrillic letter in today's text keeps today's text even if caller passed true.
        for cyrillic in ["привет мир", "hello мир", "test ё", "привіт", "българия"] {
            XCTAssertTrue(LipReadingPolicy.containsCyrillic(cyrillic), cyrillic)
            XCTAssertEqual(
                LipReadingPolicy.shouldRead(
                    config: readyConfig,
                    acoustics: .loudRoom,
                    isReaderReady: true,
                    hasValidCrops: true,
                    isLanguageSupported: true,
                    todayText: cyrillic
                ),
                .keepToday(.languageUnsupported),
                cyrillic
            )
            // Defense in depth: resolve also preserves Cyrillic text unchanged.
            let forcedRead = LipReadingPolicy.ReadDecision.read(
                modelPath: LipReadingPolicy.LocalModelPath("/Users/dev/local/flare-lips-q8.gguf")!,
                lipWeight: 0.7,
                wordBonus: 2.1,
                deadline: .milliseconds(1_000)
            )
            XCTAssertEqual(
                LipReadingPolicy.resolve(
                    todayText: cyrillic,
                    decision: forcedRead,
                    outcome: .joined(text: "english words", lipsBest: "english words")
                ),
                .init(text: cyrillic, source: .today, skipReason: .languageUnsupported),
                cyrillic
            )
        }
        XCTAssertFalse(LipReadingPolicy.containsCyrillic("Hello world 123!"))
        XCTAssertTrue(LipReadingPolicy.isEnglishSupported(todayText: "the bat sat", keyboardLanguage: "en-US"))
        XCTAssertFalse(LipReadingPolicy.isEnglishSupported(todayText: "the bat sat", keyboardLanguage: "ru-RU"))
        XCTAssertFalse(LipReadingPolicy.isEnglishSupported(todayText: "привет", keyboardLanguage: "en-US"))
        XCTAssertFalse(LipReadingPolicy.isEnglishSupported(todayText: "שלום עולם", keyboardLanguage: "en-US"))
        XCTAssertFalse(LipReadingPolicy.isEnglishSupported(
            todayText: "Wir treffen uns morgen am Bahnhof",
            keyboardLanguage: "en-US",
            isEnglishDetector: { _ in false }
        ))
        XCTAssertTrue(LipReadingPolicy.isEnglishSupported(
            todayText: "We meet at the station tomorrow",
            keyboardLanguage: "en-US",
            isEnglishDetector: { _ in true }
        ))

        XCTAssertEqual(
            LipReadingPolicy.shouldRead(
                config: readyConfig,
                acoustics: .loudRoom,
                isReaderReady: false,
                hasValidCrops: true,
                isLanguageSupported: true,
                todayText: "the bat sat"
            ),
            .keepToday(.readerNotReady)
        )
        XCTAssertEqual(
            LipReadingPolicy.shouldRead(
                config: readyConfig,
                acoustics: .whisper,
                isReaderReady: true,
                hasValidCrops: false,
                isLanguageSupported: true,
                todayText: "the bat sat"
            ),
            .keepToday(.noValidCrops)
        )
        // Zero or negative deadline must immediately keep today's text as .timedOut (REVIEW-2).
        for badDeadline in [Duration.zero, Duration.milliseconds(-10)] {
            XCTAssertEqual(
                LipReadingPolicy.shouldRead(
                    config: .init(
                        isSwitchOn: true,
                        developerModelPath: "/Users/dev/local/flare-lips-q8.gguf",
                        isModelFilePresent: true,
                        isPlatformSupported: true,
                        deadline: badDeadline
                    ),
                    acoustics: .loudRoom,
                    isReaderReady: true,
                    hasValidCrops: true,
                    isLanguageSupported: true,
                    todayText: "the bat sat"
                ),
                .keepToday(.timedOut)
            )
        }
    }

    // MARK: - Resolution: every failure/skip returns today's text byte-for-byte

    func testResolveReturnsJoinedTextWhenReadyInTime() {
        let decision = LipReadingPolicy.shouldRead(
            config: readyConfig,
            acoustics: .loudRoom,
            isReaderReady: true,
            hasValidCrops: true,
            isLanguageSupported: true,
            todayText: "the bat sat"
        )
        let res = LipReadingPolicy.resolve(
            todayText: "the bat sat",
            decision: decision,
            outcome: .joined(text: "the cat sat", lipsBest: "the cat sat")
        )
        XCTAssertEqual(res, .init(text: "the cat sat", source: .joined, skipReason: nil))
    }

    /// An answer with the ear's own words replaces nothing.
    func testResolveTakesTheSameWordsForTodaysText() {
        let decision = LipReadingPolicy.shouldRead(
            config: readyConfig,
            acoustics: .loudRoom,
            isReaderReady: true,
            hasValidCrops: true,
            isLanguageSupported: true,
            todayText: "The bat  sat."
        )
        XCTAssertEqual(
            LipReadingPolicy.resolve(
                todayText: "The bat  sat.",
                decision: decision,
                outcome: .joined(text: " The bat sat. ", lipsBest: "the cat sat")
            ),
            .init(text: "The bat  sat.", source: .today, skipReason: .sameWords)
        )
    }

    func testResolveReturnsTodayTextUnchangedInEveryOtherCase() {
        let today = "Exact today's text, unchanged."
        let readDecision = LipReadingPolicy.shouldRead(
            config: readyConfig,
            acoustics: .loudRoom,
            isReaderReady: true,
            hasValidCrops: true,
            isLanguageSupported: true,
            todayText: today
        )
        let quietDecision = LipReadingPolicy.shouldRead(
            config: readyConfig,
            acoustics: .quiet,
            isReaderReady: true,
            hasValidCrops: true,
            isLanguageSupported: true,
            todayText: today
        )

        // Quiet room ignores any outcome and keeps today's text.
        XCTAssertEqual(
            LipReadingPolicy.resolve(todayText: today, decision: quietDecision, outcome: .joined(text: "other", lipsBest: "other")),
            .init(text: today, source: .today, skipReason: .quietRoom)
        )

        // Timeout, cancel, failure, nonsense, nil, empty join all keep today's text.
        let failureCases: [(LipReadingPolicy.LipReadingOutcome?, LipReadingPolicy.SkipReason)] = [
            (.timedOut, .timedOut),
            (.cancelled, .cancelled),
            (.failed, .readerFailed),
            (.nonsense, .readerNonsense),
            (.emptyJoin, .joinEmpty),
            (.joined(text: "   ", lipsBest: nil), .joinEmpty),
            (nil, .readerFailed),
        ]
        for (outcome, reason) in failureCases {
            XCTAssertEqual(
                LipReadingPolicy.resolve(todayText: today, decision: readDecision, outcome: outcome),
                .init(text: today, source: .today, skipReason: reason),
                "reason=\(reason)"
            )
        }
    }

    func testResolveRejectsReaderNonsenseAndKeepsTodayText() {
        let today = "the bat sat on the mat"
        let decision = LipReadingPolicy.shouldRead(
            config: readyConfig,
            acoustics: .loudRoom,
            isReaderReady: true,
            hasValidCrops: true,
            isLanguageSupported: true,
            todayText: today
        )

        let nonsenseSamples = [
            "<unk> ▁cat </s>",
            "the\0cat",
            "the \u{FFFD} cat",
            "привет мир",
            "!!! @@@ ### $$$",
            "the the the the the the",
            "xkqjz vbnmp qwrtp",
            "one", // severe word collapse from 6 words to 1
            Array(repeating: "extra", count: 25).joined(separator: " "),
            String(repeating: "a", count: 40),
        ]
        for bad in nonsenseSamples {
            XCTAssertFalse(
                LipReadingPolicy.isPlausibleJoinedText(bad, forTodayText: today),
                "should reject nonsense: \(bad)"
            )
            XCTAssertEqual(
                LipReadingPolicy.resolve(
                    todayText: today,
                    decision: decision,
                    outcome: .joined(text: bad, lipsBest: nil)
                ),
                .init(text: today, source: .today, skipReason: .readerNonsense),
                "nonsense must fall back to today: \(bad)"
            )
        }

        // Legitimate English lip correction passes plausibility check.
        XCTAssertTrue(LipReadingPolicy.isPlausibleJoinedText("the cat sat on the mat", forTodayText: today))
    }

    func testResolveOptionalSilentEarFallback() {
        let decision = LipReadingPolicy.shouldRead(
            config: readyConfig,
            acoustics: .whisper,
            isReaderReady: true,
            hasValidCrops: true,
            isLanguageSupported: true,
            todayText: "hello"
        )
        // An echo cannot replace the word even when the optional fallback is on.
        XCTAssertEqual(
            LipReadingPolicy.resolve(
                todayText: "hello",
                decision: decision,
                outcome: .joined(text: "hello", lipsBest: "hello my good friend"),
                allowLipsAloneWhenEarSilent: true
            ),
            .init(text: "hello", source: .today, skipReason: .sameWords)
        )
        // Off by default: keeps joined text.
        XCTAssertEqual(
            LipReadingPolicy.resolve(
                todayText: "hello",
                decision: decision,
                outcome: .joined(text: "hello there", lipsBest: "hello my good friend"),
                allowLipsAloneWhenEarSilent: false
            ),
            .init(text: "hello there", source: .joined, skipReason: nil)
        )
        // When explicitly enabled and ear heard < 1/3 as many words as lips: uses lipsBest.
        XCTAssertEqual(
            LipReadingPolicy.resolve(
                todayText: "hello",
                decision: decision,
                outcome: .joined(text: "hello there", lipsBest: "hello my good friend"),
                allowLipsAloneWhenEarSilent: true
            ),
            .init(text: "hello my good friend", source: .lipsAlone, skipReason: nil)
        )
        // Equal joined and lipsBest with non-silent ear must stay .joined, not .lipsAlone (REVIEW-2).
        XCTAssertEqual(
            LipReadingPolicy.resolve(
                todayText: "the bat sat",
                decision: decision,
                outcome: .joined(text: "the cat sat", lipsBest: "the cat sat"),
                allowLipsAloneWhenEarSilent: true
            ),
            .init(text: "the cat sat", source: .joined, skipReason: nil)
        )
        // Configuration.allowLipsAloneWhenEarSilent flows through ReadDecision.read directly (REVIEW-2 Doubts).
        let configAllowingLipsAlone = LipReadingPolicy.Configuration(
            isSwitchOn: true,
            developerModelPath: "/Users/dev/local/flare-lips-q8.gguf",
            isModelFilePresent: true,
            isPlatformSupported: true,
            allowLipsAloneWhenEarSilent: true
        )
        let decisionAllowingLipsAlone = LipReadingPolicy.shouldRead(
            config: configAllowingLipsAlone,
            acoustics: .whisper,
            isReaderReady: true,
            hasValidCrops: true,
            isLanguageSupported: true,
            todayText: "hello"
        )
        XCTAssertEqual(
            decisionAllowingLipsAlone,
            .read(
                modelPath: LipReadingPolicy.LocalModelPath("/Users/dev/local/flare-lips-q8.gguf")!,
                lipWeight: 0.7,
                wordBonus: 2.1,
                deadline: .milliseconds(1_000),
                allowLipsAloneWhenEarSilent: true
            )
        )
        XCTAssertEqual(
            LipReadingPolicy.resolve(
                todayText: "hello",
                decision: decisionAllowingLipsAlone,
                outcome: .joined(text: "hello there", lipsBest: "hello my good friend")
            ),
            .init(text: "hello my good friend", source: .lipsAlone, skipReason: nil)
        )
        // Nonsense lipsBest is rejected even when allowLipsAloneWhenEarSilent is true.
        XCTAssertEqual(
            LipReadingPolicy.resolve(
                todayText: "hello",
                decision: decisionAllowingLipsAlone,
                outcome: .joined(text: "hello there", lipsBest: "<unk> one two three four")
            ),
            .init(text: "hello there", source: .joined, skipReason: nil)
        )
    }

    // MARK: - Port value validation

    func testCropSequenceValidation() {
        let frame = [UInt8](repeating: 128, count: LipCropSequence.pixelsPerFrame)
        let good = LipCropSequence(
            frameCount: 2,
            lip: frame + frame,
            face: frame + frame,
            faceSeen: [true, false],
            firstFrameTimestamp: 1.0
        )
        XCTAssertTrue(good.isValid)
        XCTAssertEqual(good.seenCount, 1)
        XCTAssertEqual(good.seenFraction, 0.5)

        let noFace = LipCropSequence(
            frameCount: 2,
            lip: frame + frame,
            face: frame + frame,
            faceSeen: [false, false],
            firstFrameTimestamp: 1.0
        )
        XCTAssertFalse(noFace.isValid)

        let wrongSize = LipCropSequence(
            frameCount: 2,
            lip: frame,
            face: frame + frame,
            faceSeen: [true, true],
            firstFrameTimestamp: 1.0
        )
        XCTAssertFalse(wrongSize.isValid)

        // Overflow in height * bytesPerRow must return false instead of trapping (REVIEW-2).
        let overflowFrame = LipCameraFrame(
            timestampSeconds: 0.0,
            width: 1,
            height: .max,
            bytesPerRow: 2,
            luma: Data()
        )
        XCTAssertFalse(overflowFrame.isValid)
    }
}
