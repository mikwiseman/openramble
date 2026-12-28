import XCTest
@testable import DictationCore

/// Verifies `SentencePieceCutter` locally using small synthetic Unigram and BPE
/// models (covering Viterbi optimal cuts vs greedy, tie-breaking, normalization,
/// dummy prefix, user-defined pieces, unknown/byte fallback, and dict IDs).
///
/// Full parity against Python `sentencepiece` on every word in
/// `files/numbers/mosi.json` is verified in one command by
/// `research/camera-2026-12/reader/check_spm.py`.
final class SentencePieceCutterTests: XCTestCase {
    private func makeUnigramCutter(
        byteFallback: Bool = false,
        normalizerName: String = "nmt_nfkc",
        addDummyPrefix: Bool = true
    ) -> SentencePieceCutter {
        var entries: [SentencePieceCutter.Entry] = [
            .init(piece: "<unk>", score: 0.0, type: .unknown),
            .init(piece: "<s>", score: 0.0, type: .control),
            .init(piece: "</s>", score: 0.0, type: .control),
            .init(piece: "\u{2581}", score: -4.0),
            .init(piece: "\u{2581}the", score: -1.2),
            .init(piece: "\u{2581}cat", score: -2.0),
            .init(piece: "\u{2581}ca", score: -1.8),
            .init(piece: "t", score: -3.5),
            .init(piece: "s", score: -2.5),
            .init(piece: "\u{2581}a", score: -2.0),
            .init(piece: "b", score: -2.0),
            .init(piece: "c", score: -2.0),
            .init(piece: "\u{2581}ab", score: -3.0),
            .init(piece: "bc", score: -2.5),
            .init(piece: "\u{2581}abc", score: -6.0),
            // Exact tie: ("\u{2581}x" + "yz" = -3.0 + -3.0 = -6.0) vs ("\u{2581}xy" + "z" = -3.0 + -3.0 = -6.0)
            .init(piece: "\u{2581}x", score: -3.0),
            .init(piece: "yz", score: -3.0),
            .init(piece: "\u{2581}xy", score: -3.0),
            .init(piece: "z", score: -3.0),
            .init(piece: "\u{2581}don", score: -2.1),
            .init(piece: "'", score: -1.9),
            .init(piece: "SPECIAL", score: -9.0, type: .userDefined),
        ]
        if byteFallback {
            for b in 0..<256 {
                let hex = String(format: "<0x%02X>", UInt32(b))
                entries.append(.init(piece: hex, score: 0.0, type: .byte))
            }
        }
        return SentencePieceCutter(
            entries: entries,
            spec: .init(
                modelType: .unigram,
                unkID: 0,
                byteFallback: byteFallback,
                addDummyPrefix: addDummyPrefix,
                normalizerName: normalizerName
            )
        )
    }

    func testUnigramViterbiBeatsGreedyLongestMatch() {
        let cutter = makeUnigramCutter()
        // Greedy longest match would pick "▁abc" (-6.0).
        // Optimal Viterbi picks "▁a" (-2.0) + "bc" (-2.5) = -4.5.
        XCTAssertEqual(cutter.encodePieces("abc"), ["\u{2581}a", "bc"])
        // "cat" -> "▁cat" (-2.0) beats "▁ca" (-1.8) + "t" (-3.5) = -5.3.
        XCTAssertEqual(cutter.encodePieces("cat"), ["\u{2581}cat"])
        XCTAssertEqual(cutter.encodePieces("cats"), ["\u{2581}cat", "s"])
        XCTAssertEqual(cutter.encodePieces("don't"), ["\u{2581}don", "'", "t"])
    }

    func testUnigramExactTieFollowsSentencePieceLongestEndingRule() {
        let cutter = makeUnigramCutter()
        // Both ["▁x", "yz"] and ["▁xy", "z"] score -6.0.
        // At end="z", "yz" starts at earlier begin_pos than "z", so Lattice::Viterbi
        // strict `>` keeps ["▁x", "yz"].
        XCTAssertEqual(cutter.encodePieces("xyz"), ["\u{2581}x", "yz"])
    }

    func testNormalizationEmptyWhitespaceAndCaseFold() {
        let cutter = makeUnigramCutter()
        XCTAssertEqual(cutter.encodePieces(""), [])
        XCTAssertEqual(cutter.encodePieces("   \t\n  "), [])
        XCTAssertEqual(cutter.encodePieces("  the   cat  "), ["\u{2581}the", "\u{2581}cat"])
        // Control chars dropped by nmt_nfkc
        XCTAssertEqual(cutter.encodePieces("c\u{200B}a\u{FEFF}t"), ["\u{2581}cat"])
        // Fullwidth NFKC folded to ASCII
        XCTAssertEqual(cutter.encodePieces("\u{FF43}\u{FF41}\u{FF54}"), ["\u{2581}cat"])

        let cf = makeUnigramCutter(normalizerName: "nmt_nfkc_cf")
        XCTAssertEqual(cf.encodePieces("CATS"), ["\u{2581}cat", "s"])
    }

    func testUserDefinedUnknownMergingAndByteFallback() {
        let noFallback = makeUnigramCutter(byteFallback: false)
        // User-defined piece gets score 0.0 and is never split.
        XCTAssertEqual(noFallback.encodePieces("SPECIAL"), ["\u{2581}", "SPECIAL"])
        // Consecutive unknown characters merge into one surface piece.
        XCTAssertEqual(noFallback.encodePieces("q?!"), ["\u{2581}", "q?!" ])

        let withFallback = makeUnigramCutter(byteFallback: true)
        XCTAssertEqual(
            withFallback.encodePieces("é"),
            ["\u{2581}", "<0xC3>", "<0xA9>"]
        )
    }

    func testDictIDMappingUsesUnk3ForMissingPieces() {
        let cutter = makeUnigramCutter()
        let dict = SentencePieceCutter.buildDictTable([
            "<s>", "<pad>", "</s>", "<unk>",
            "\u{2581}", "\u{2581}cat", "s",
        ])
        XCTAssertEqual(cutter.encodeDictIDs("cats", dict: dict), [5, 6])
        // "▁the" is in spm.model but absent from dict -> maps to 3 (<unk>).
        XCTAssertEqual(cutter.encodeDictIDs("the", dict: dict), [3])
        // Unknown character "q" -> "▁" (4), "q" absent from dict -> 3 (<unk>).
        XCTAssertEqual(cutter.encodeDictIDs("q", dict: dict), [4, 3])
    }

    func testBPEModelMergesByHighestScore() {
        let bpe = SentencePieceCutter(
            entries: [
                .init(piece: "<unk>", score: 0.0, type: .unknown),
                .init(piece: "\u{2581}", score: -10.0),
                .init(piece: "c", score: -10.0),
                .init(piece: "a", score: -10.0),
                .init(piece: "t", score: -10.0),
                .init(piece: "s", score: -10.0),
                .init(piece: "\u{2581}c", score: -2.0),
                .init(piece: "at", score: -1.0),
                .init(piece: "\u{2581}cat", score: -3.0),
            ],
            spec: .init(modelType: .bpe)
        )
        // "at" (-1.0) merges before "▁c" (-2.0), leaving ["▁", "c", "at"] -> ["▁c", "at"] -> ["▁cat"] + "s".
        XCTAssertEqual(bpe.encodePieces("cats"), ["\u{2581}cat", "s"])
    }
}
