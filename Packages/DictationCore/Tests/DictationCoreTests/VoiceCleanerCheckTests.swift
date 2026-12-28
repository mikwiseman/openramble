import XCTest
@testable import DictationCore

final class VoiceCleanerCheckTests: XCTestCase {
    private let publicIDs = VoiceCleanerCheck.publicClips.sorted()

    private func line(
        _ id: String, share: Double = 0.4, plain: String = "Hello there.", plainLikeness: Double = 0.5,
        cleaned: String? = "Hello.", cleanedLikeness: Double? = 0.7, used: String = "cleaned"
    ) -> String {
        var fields = [
            #""id": "\#(id)", "clip": "clips/\#(id).wav", "voice": "voices/a.wav", "language": "en""#,
            #""right": "Hello.", "share": \#(share), "plain": "\#(plain)", "plain_likeness": \#(plainLikeness)"#,
            #""used": "\#(used)""#,
        ]
        if let cleaned { fields.append(#""cleaned": "\#(cleaned)""#) }
        if let cleanedLikeness { fields.append(#""cleaned_likeness": \#(cleanedLikeness)"#) }
        return "{\(fields.joined(separator: ", "))}"
    }

    private func expected(_ lines: [String]) throws -> [VoiceCleanerCheck.Expected] {
        try VoiceCleanerCheck.expected(in: Data((lines.joined(separator: "\n") + "\n").utf8))
    }

    private func measured(
        used: VoiceCleanerCheck.Reading = .cleaned, text: String = "Hello.", share: Double? = 0.4,
        plain: Float? = 0.5, cleaned: Float? = 0.7
    ) -> VoiceCleanerCheck.Measured {
        .init(used: used, text: text, share: share, plainLikeness: plain, cleanedLikeness: cleaned)
    }

    /// 60 clips, of which the first so many differ in one thing each.
    private func check(
        clips: Int = 60, used: Int = 0, text: Int = 0, share: Int = 0, likeness: Int = 0, notRun: Int = 0
    ) throws -> VoiceCleanerCheck {
        var check = VoiceCleanerCheck()
        let ids = (0..<clips).map { $0 < publicIDs.count ? publicIDs[$0] : "more-\($0)" }
        for (index, one) in try expected(ids.map { line($0) }).enumerated() {
            check.record(one, index >= clips - notRun ? nil : measured(
                used: index < used ? .plain : .cleaned,
                text: index < text ? "Something else" : "Hello.",
                share: index < share ? 0.43 : 0.4,
                cleaned: index < likeness ? 0.73 : 0.7
            ))
        }
        return check
    }

    func testTheMarksAreTheOnesOfTheHandover() {
        XCTAssertEqual(VoiceCleanerCheck.clipsNeeded, 60)
        XCTAssertEqual(VoiceCleanerCheck.usedNeeded, 58)
        XCTAssertEqual(VoiceCleanerCheck.textNeeded, 50)
        XCTAssertEqual(VoiceCleanerCheck.shareNeeded, 57)
        XCTAssertEqual(VoiceCleanerCheck.likenessNeeded, 57)
        XCTAssertEqual(VoiceCleanerCheck.tolerance, 0.02)
    }

    func testEachMarkIsMetExactlyAndMissedByOne() throws {
        XCTAssertTrue(try check().passed)
        XCTAssertTrue(try check(used: 2, text: 10, share: 3, likeness: 3).passed)
        XCTAssertFalse(try check(used: 3).passed)
        XCTAssertFalse(try check(text: 11).passed)
        XCTAssertFalse(try check(share: 4).passed)
        XCTAssertFalse(try check(likeness: 4).passed)
    }

    func testAClipThatWasNotRunAgreesInNothing() throws {
        let two = try check(notRun: 2)
        XCTAssertEqual([two.usedAgree, two.textAgree, two.shareAgree, two.likenessAgree], [58, 58, 58, 58])
        XCTAssertTrue(two.passed)
        XCTAssertFalse(try check(notRun: 3).passed)
        XCTAssertFalse(try check(used: 1, notRun: 2).passed, "both count against the same mark")
    }

    func testTheMarksAreOutOfSixtyAndNothingElse() throws {
        XCTAssertFalse(try check(clips: 59).passed)
        XCTAssertFalse(try check(clips: 61).passed, "more clips must not make the marks easier")
        XCTAssertFalse(VoiceCleanerCheck().passed)
    }

    func testTheLastLineSaysPassedOrNotWithEveryMark() throws {
        XCTAssertEqual(
            try check(used: 1, text: 4).formatted().split(separator: "\n").last,
            "PASSED: of 60 clips (60 needed) used 59 (58), text 56 (50), share 60 (57), likeness 60 (57)"
        )
        XCTAssertEqual(
            try check(used: 3, notRun: 1).formatted().split(separator: "\n").last,
            "NOT PASSED: of 60 clips (60 needed) used 56 (58), text 59 (50), share 59 (57), likeness 59 (57)"
        )
    }

    func testTheIDsOfThePublicClipsThatDifferAreNamed() throws {
        XCTAssertEqual(VoiceCleanerCheck.publicClips.count, 60)
        XCTAssertTrue(VoiceCleanerCheck.publicClips.contains("CR-TalkOver-RU-0009"))
        let publicCheck = try check(used: 1, text: 2, notRun: 1)
        XCTAssertFalse(publicCheck.formatted().contains(publicIDs[0]))
        let report = publicCheck.formatted(includePublicIDs: true)
        XCTAssertTrue(report.contains("\nused differs: \(publicIDs[0])\n"))
        XCTAssertTrue(report.contains("\ntext differs: \(publicIDs[0]) \(publicIDs[1])\n"))
        XCTAssertTrue(report.contains("\nnot run: \(publicIDs[59])\n"))
        XCTAssertFalse(report.contains("share differs"))
        XCTAssertFalse(report.contains("Hello"), "never a text")
        XCTAssertFalse(try check(clips: 1, used: 1).formatted(includePublicIDs: true).contains(publicIDs[0]))
    }

    func testOneClipFromElsewhereAndNoIDIsNamedAtAll() throws {
        var check = VoiceCleanerCheck()
        for one in try expected([line(publicIDs[0]), line("letter-to-anna")]) {
            check.record(one, measured(used: .plain, text: "Something else", share: nil, plain: nil, cleaned: nil))
        }
        let report = check.formatted(includePublicIDs: true)
        XCTAssertFalse(report.contains("letter"))
        XCTAssertFalse(report.contains(publicIDs[0]))
        XCTAssertFalse(report.contains("differs"))
        XCTAssertTrue(report.hasPrefix("clips: 2, not run: 0\n"))
        XCTAssertEqual(check.usedAgree, 0)
    }

    func testTwoHundredthsIsWithinAndMoreIsNot() throws {
        for (share, plain, cleaned, shareAgrees, likenessAgrees) in [
            (0.3155, 0.746, 0.8547, true, true), (0.2755, 0.706, 0.8947, true, true),
            (0.3157, 0.7462, 0.8747, false, false), (0.2753, 0.726, 0.8545, false, false),
        ] as [(Double, Float, Float, Bool, Bool)] {
            var check = VoiceCleanerCheck()
            let one = try expected([line("a", share: 0.2955, plainLikeness: 0.726, cleanedLikeness: 0.8747)])[0]
            check.record(one, measured(share: share, plain: plain, cleaned: cleaned))
            XCTAssertEqual(check.shareAgree, shareAgrees ? 1 : 0, "\(share)")
            XCTAssertEqual(check.likenessAgree, likenessAgrees ? 1 : 0, "\(plain) \(cleaned)")
        }
    }

    func testOneFloatOutsideTheLikenessLimitIsAMiss() throws {
        let one = try expected([line("a")])[0]
        for value in [Float(0.52).nextUp, Float(0.48).nextDown] {
            var check = VoiceCleanerCheck()
            check.record(one, measured(plain: value))
            XCTAssertEqual(check.likenessAgree, 0)
        }
    }

    func testBothLikenessesCountWhereTheClipWasCleaned() throws {
        let cleaned = try expected([line("a")])[0]
        let plain = try expected([line("a", cleaned: nil, cleanedLikeness: nil, used: "plain")])[0]
        for (one, plainLikeness, cleanedLikeness, agrees) in [
            (cleaned, 0.5, nil, false), (cleaned, nil, 0.7, false), (cleaned, 0.5, .nan, false),
            (cleaned, 0.5, 0.7, true), (plain, 0.5, nil, true), (plain, 0.5, 0.1, true), (plain, nil, nil, false),
        ] as [(VoiceCleanerCheck.Expected, Float?, Float?, Bool)] {
            var check = VoiceCleanerCheck()
            check.record(one, measured(plain: plainLikeness, cleaned: cleanedLikeness))
            XCTAssertEqual(check.likenessAgree, agrees ? 1 : 0)
        }
    }

    func testTheTextThatCountsIsComparedSignForSign() throws {
        let kept = try expected([line("a", used: "plain")])[0]
        XCTAssertEqual(kept.text, "Hello there.", "the cleaned text was there and didn't count")
        for (text, agrees, words) in [
            ("Hello there.", 1, 1), (" Hello there.\n", 1, 1), ("Hello there", 0, 1), ("hello, there.", 0, 1),
            ("Hello.", 0, 0), ("", 0, 0),
        ] {
            var check = VoiceCleanerCheck()
            check.record(kept, measured(used: .plain, text: text))
            XCTAssertEqual(check.textAgree, agrees, text)
            XCTAssertEqual(check.sameWords, words, text)
        }
        // Nothing heard and nothing typed is the right answer too.
        var check = VoiceCleanerCheck()
        check.record(
            try expected([line("a", plain: "", cleaned: nil, cleanedLikeness: nil, used: "plain")])[0],
            measured(used: .plain, text: "")
        )
        XCTAssertEqual(check.textAgree, 1)
    }

    func testABadFileIsRefusedAndOnlyTheLineIsNamed() throws {
        func failure(_ text: String) -> VoiceCleanerCheck.Failure? {
            do { _ = try VoiceCleanerCheck.expected(in: Data(text.utf8)); return nil }
            catch { return error as? VoiceCleanerCheck.Failure }
        }
        XCTAssertEqual(failure(""), .noLines)
        XCTAssertEqual(failure("\n \r\n"), .noLines)
        XCTAssertEqual(failure(line("a") + "\n\nnot json\n"), .unreadableLine(3))
        XCTAssertEqual(failure(line("a", used: "both")), .unreadableLine(1))
        XCTAssertEqual(failure(line("a", cleaned: nil)), .unreadableLine(1), "it counts, so it has to be there")
        XCTAssertEqual(failure(line("a", cleanedLikeness: nil)), .unreadableLine(1))
        XCTAssertEqual(failure(line("a") + "\n" + line("b") + "\n" + line("a")), .sameIDTwice(3))
        XCTAssertNil(failure(line("a") + "\r\n" + line("b") + "\r\n"))
    }
}
