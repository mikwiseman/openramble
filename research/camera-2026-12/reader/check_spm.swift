import Foundation

// Standalone CLI verifier for SentencePieceCutter.swift.
// Compiled directly with swiftc alongside SentencePieceCutter.swift (no swift build,
// no Xcode), invoked by check_spm.py on either a synthetic model or real
// spm.model + dict.wrd.txt + files/numbers/mosi.json.

struct SPMCheckPayload: Decodable {
    struct EntryJSON: Decodable {
        let piece: String
        let score: Float
        let type: UInt32
    }
    struct SpecJSON: Decodable {
        let model_type: Int
        let unk_id: Int
        let byte_fallback: Bool
        let add_dummy_prefix: Bool
        let remove_extra_whitespaces: Bool
        let escape_whitespaces: Bool
        let treat_whitespace_as_suffix: Bool
        let normalizer_name: String
    }
    struct WordCase: Decodable {
        let word: String
        let expected_pieces: [String]
        let expected_ids: [Int]
    }

    let spec: SpecJSON
    let entries: [EntryJSON]
    let dict_symbols: [String]
    let cases: [WordCase]
}

@main
struct CheckSPM {
    static func main() {
        guard CommandLine.arguments.count >= 2 else {
            fputs("usage: check_spm PAYLOAD.json\n", stderr)
            exit(2)
        }
        let path = CommandLine.arguments[1]
        guard let data = FileManager.default.contents(atPath: path) else {
            fputs("cannot read \(path)\n", stderr)
            exit(2)
        }
        let payload: SPMCheckPayload
        do {
            payload = try JSONDecoder().decode(SPMCheckPayload.self, from: data)
        } catch {
            fputs("decode error: \(error)\n", stderr)
            exit(2)
        }

        let entries = payload.entries.map { e in
            SentencePieceCutter.Entry(
                piece: e.piece,
                score: e.score,
                type: SentencePieceCutter.PieceType(rawValue: e.type) ?? .normal
            )
        }
        let spec = SentencePieceCutter.Spec(
            modelType: SentencePieceCutter.ModelType(rawValue: payload.spec.model_type) ?? .unigram,
            unkID: payload.spec.unk_id,
            byteFallback: payload.spec.byte_fallback,
            addDummyPrefix: payload.spec.add_dummy_prefix,
            removeExtraWhitespaces: payload.spec.remove_extra_whitespaces,
            escapeWhitespaces: payload.spec.escape_whitespaces,
            treatWhitespaceAsSuffix: payload.spec.treat_whitespace_as_suffix,
            normalizerName: payload.spec.normalizer_name
        )
        let cutter = SentencePieceCutter(entries: entries, spec: spec)
        let dict = SentencePieceCutter.buildDictTable(payload.dict_symbols)

        var failures = 0
        for c in payload.cases {
            let gotPieces = cutter.encodePieces(c.word)
            let gotIDs = cutter.encodeDictIDs(c.word, dict: dict, unkID: 3)
            if gotPieces != c.expected_pieces || gotIDs != c.expected_ids {
                if failures < 20 {
                    print("FAIL [\(c.word)]:")
                    print("  got  pieces=\(gotPieces) ids=\(gotIDs)")
                    print("  want pieces=\(c.expected_pieces) ids=\(c.expected_ids)")
                }
                failures += 1
            }
        }

        if failures == 0 {
            print("OK: all \(payload.cases.count) words match SentencePiece pieces and dict IDs exactly")
        } else {
            print("FAILED: \(failures) of \(payload.cases.count) words mismatched")
            exit(1)
        }
    }
}
