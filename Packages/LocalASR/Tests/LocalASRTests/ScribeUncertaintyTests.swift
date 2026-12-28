#if os(macOS)
import Foundation
import XCTest
@testable import LocalASR

final class ScribeUncertaintyTests: XCTestCase {
    private func makeToken(
        id: Int32,
        piece: String,
        lp0: Float,
        margin: Float,
        entropy: Float,
        frame: Float,
        startsWord: Bool = false,
        runnerUps: [(Int32, String, Float, Bool)] = []
    ) -> ScribeTokenUncertainty {
        var cands: [ScribeTokenCandidate] = [
            ScribeTokenCandidate(
                tokenID: id, piece: piece, logprob: lp0,
                startsWord: startsWord, isSpecial: false
            ),
        ]
        if runnerUps.isEmpty {
            cands.append(ScribeTokenCandidate(
                tokenID: id + 1000, piece: " alt", logprob: lp0 - margin,
                startsWord: startsWord, isSpecial: false
            ))
        } else {
            for (cid, cp, clp, spec) in runnerUps {
                cands.append(ScribeTokenCandidate(
                    tokenID: cid, piece: cp, logprob: clp,
                    startsWord: cp.hasPrefix(" "), isSpecial: spec
                ))
            }
        }
        return ScribeTokenUncertainty(
            tokenID: id,
            candidates: cands,
            margin: margin,
            entropy: entropy,
            pieceFrame: frame
        )
    }

    func testGroupsMultiPieceWordsAndAggregatesUncertaintyStats() {
        let t0 = makeToken(
            id: 10, piece: " Da", lp0: -0.6, margin: 0.25, entropy: 1.4, frame: 10.0, startsWord: true,
            runnerUps: [
                (11, " Docker", -0.85, false),
                (12, " Do", -1.2, false),
                (3, "<|endoftext|>", -3.0, true),
            ]
        )
        let t1 = makeToken(
            id: 20, piece: "kary", lp0: -0.1, margin: 3.5, entropy: 0.2, frame: 12.0, startsWord: false
        )
        let t2 = makeToken(
            id: 30, piece: " works", lp0: -0.02, margin: 5.2, entropy: 0.05, frame: 16.0, startsWord: true
        )
        let pieces: [Int32: ScribeWordUncertainty.RawPiece] = [
            10: .init(bytes: Array(" Da".utf8), isSpecial: false),
            20: .init(bytes: Array("kary".utf8), isSpecial: false),
            30: .init(bytes: Array(" works".utf8), isSpecial: false),
        ]

        let words = ScribeWordUncertainty.group(tokens: [t0, t1, t2]) { pieces[$0]! }
        XCTAssertEqual(words.count, 2)

        XCTAssertEqual(words[0].word, "Dakary")
        XCTAssertEqual(words[0].minTokenMargin, 0.25, accuracy: 1e-6)
        XCTAssertEqual(words[0].minTokenLogprob, -0.6, accuracy: 1e-6)
        XCTAssertEqual(words[0].sumTokenLogprob, -0.7, accuracy: 1e-6)
        XCTAssertEqual(words[0].maxTokenEntropy, 1.4, accuracy: 1e-6)
        XCTAssertEqual(words[0].startFrame, 10.0, accuracy: 1e-6)
        XCTAssertEqual(words[0].endFrame, 12.0, accuracy: 1e-6)
        XCTAssertEqual(words[0].startMs, 800)
        XCTAssertEqual(words[0].endMs, 1040)
        XCTAssertEqual(words[0].tokens.count, 2)
        // Weakest token is t0 (" Da"); runner-ups include both substituted and standalone single-piece "Docker",
        // while special token "<|endoftext|>" is excluded.
        XCTAssertTrue(words[0].alternatives.contains("Docker"))
        XCTAssertTrue(words[0].alternatives.contains("Dokary"))
        XCTAssertFalse(words[0].alternatives.contains(where: { $0.contains("endoftext") }))

        XCTAssertEqual(words[1].word, "works")
        XCTAssertEqual(words[1].minTokenMargin, 5.2, accuracy: 1e-6)
        XCTAssertEqual(words[1].startMs, 1280)
        XCTAssertEqual(words[1].endMs, 1360)
    }

    func testReconstructsUTF8ByteFallbackAndSkipsSpecialAndSpaceOnlyTokens() {
        let special = ScribeTokenUncertainty(
            tokenID: 1,
            candidates: [ScribeTokenCandidate(tokenID: 1, piece: "<|nospeech|>", logprob: -0.1, startsWord: false, isSpecial: true)],
            margin: 1.0, entropy: 0.1, pieceFrame: 0.0
        )
        let tCaf = makeToken(id: 100, piece: " caf", lp0: -0.05, margin: 4.0, entropy: 0.1, frame: 2.0, startsWord: true)
        let tC3  = makeToken(id: 101, piece: "", lp0: -0.2, margin: 1.5, entropy: 0.5, frame: 3.0)
        let tA9  = makeToken(id: 102, piece: "", lp0: -0.1, margin: 2.0, entropy: 0.3, frame: 3.5)
        let tSp  = makeToken(id: 103, piece: " ", lp0: -0.01, margin: 6.0, entropy: 0.01, frame: 4.0, startsWord: true)
        let tTwo = makeToken(id: 104, piece: "foo bar", lp0: -0.3, margin: 0.9, entropy: 0.8, frame: 5.0)

        let pieces: [Int32: ScribeWordUncertainty.RawPiece] = [
            1:   .init(bytes: Array("<|nospeech|>".utf8), isSpecial: true),
            100: .init(bytes: Array(" caf".utf8), isSpecial: false),
            101: .init(bytes: [0xC3], isSpecial: false),
            102: .init(bytes: [0xA9], isSpecial: false),
            103: .init(bytes: [0x20], isSpecial: false),
            104: .init(bytes: Array("foo bar".utf8), isSpecial: false),
        ]

        let words = ScribeWordUncertainty.group(tokens: [special, tCaf, tC3, tA9, tSp, tTwo]) { pieces[$0]! }
        XCTAssertEqual(words.map(\.word), ["café", "foo", "bar"])
        XCTAssertEqual(words[0].minTokenMargin, 1.5, accuracy: 1e-6)
        XCTAssertEqual(words[0].tokens.map(\.tokenID), [100, 101, 102])
        XCTAssertEqual(words[1].tokens.map(\.tokenID), [104])
        XCTAssertEqual(words[2].tokens.map(\.tokenID), [104])
    }

    func testEmptyTokensGroupToEmptyWords() {
        let words = ScribeWordUncertainty.group(tokens: []) { _ in .init(bytes: [], isSpecial: false) }
        XCTAssertTrue(words.isEmpty)
    }

    func testOreScribeReaderParityAndInvariantsWhenModelIsAvailable() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let model = environment["OPENRAMBLE_TEST_ENGLISH_EAR"] else {
            throw XCTSkip("set OPENRAMBLE_TEST_ENGLISH_EAR, and OPENRAMBLE_TEST_ENGLISH_AUDIO for the words")
        }
        let modelURL = URL(fileURLWithPath: model)

        let reader = try XCTUnwrap(OreScribeReader(modelURL))
        let silence = [Float](repeating: 0, count: 16_000)
        let silentRes = reader.readWithUncertainty(silence, knowing: "", until: .init())
        XCTAssertEqual(silentRes.reading, .text(""))
        XCTAssertTrue(silentRes.tokens.isEmpty)
        XCTAssertTrue(silentRes.words.isEmpty)

        guard let audio = environment["OPENRAMBLE_TEST_ENGLISH_AUDIO"] else { return }

        let samples = try AudioFileReader().samples(from: URL(fileURLWithPath: audio))
        let baseline = reader.read(samples, knowing: "", until: .init())
        let measured = reader.readWithUncertainty(samples, knowing: "", until: .init())
        let after = reader.read(samples, knowing: "", until: .init())

        XCTAssertEqual(measured.reading, baseline, "readWithUncertainty must match read bit-for-bit")
        XCTAssertEqual(after, baseline, "subsequent regular read must remain identical")

        guard case .text(let transcript) = measured.reading, !transcript.isEmpty else {
            return XCTFail("no words in the English clip")
        }
        XCTAssertFalse(measured.tokens.isEmpty)
        XCTAssertEqual(measured.words.map(\.word).joined(separator: " "), transcript)

        for tok in measured.tokens {
            XCTAssertEqual(tok.candidates.count, 5)
            XCTAssertEqual(tok.tokenID, tok.candidates[0].tokenID)
            XCTAssertGreaterThanOrEqual(tok.margin, 0)
            XCTAssertEqual(tok.margin, tok.candidates[0].logprob - tok.candidates[1].logprob, accuracy: 1e-5)
            XCTAssertGreaterThanOrEqual(tok.entropy, 0)
            XCTAssertGreaterThanOrEqual(tok.pieceFrame, 0)
            var psum = 0.0
            for k in 0..<tok.candidates.count {
                XCTAssertLessThanOrEqual(tok.candidates[k].logprob, 0)
                if k > 0 {
                    XCTAssertGreaterThanOrEqual(tok.candidates[k - 1].logprob, tok.candidates[k].logprob)
                }
                psum += exp(Double(tok.candidates[k].logprob))
            }
            XCTAssertLessThanOrEqual(psum, 1.0)
        }
    }
}
#endif
