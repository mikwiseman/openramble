import XCTest
@testable import DictationCore

/// Compact, zero-cloud dictionary sync links (`openramble://dictionary?...`)
/// move personal terms and voice snippets cleanly between Mac, iPhone, and AI CLIs.
final class DictionarySyncLinkTests: XCTestCase {
    func testRoundTripReplacementsAndSnippets() throws {
        let replacements = [
            DictionaryReplacement(spoken: "open ramble", written: "OpenRamble"),
            DictionaryReplacement(spoken: "вай вай", written: "WaiWai", inflects: false),
            DictionaryReplacement(spoken: "центр", written: "Sentry", noAcousticBoost: true, allowsPhoneticMatching: false),
        ]
        let snippets = [
            VoiceSnippet(trigger: "my calendar", expansion: "https://cal.example.com/mik"),
            VoiceSnippet(trigger: "мой email", expansion: "hi@example.com"),
        ]

        let url = try DictionarySyncLink.encode(replacements, snippets: snippets)
        XCTAssertTrue(DictionarySyncLink.isDictionaryURL(url))
        XCTAssertEqual(url.scheme, "openramble")
        XCTAssertEqual(url.host, "dictionary")

        let decoded = try DictionarySyncLink.decode(url)
        XCTAssertEqual(decoded.replacements.map(\.spoken), replacements.map(\.spoken))
        XCTAssertEqual(decoded.replacements.map(\.written), replacements.map(\.written))
        XCTAssertEqual(decoded.replacements.map(\.inflects), replacements.map(\.inflects))
        XCTAssertEqual(decoded.replacements.map(\.noAcousticBoost), replacements.map(\.noAcousticBoost))
        XCTAssertEqual(decoded.replacements.map(\.allowsPhoneticMatching), replacements.map(\.allowsPhoneticMatching))
        XCTAssertEqual(decoded.snippets.map(\.trigger), snippets.map(\.trigger))
        XCTAssertEqual(decoded.snippets.map(\.expansion), snippets.map(\.expansion))
    }

    func testUncompressedJSONQueryParamDecodes() throws {
        let json = """
        {"openRambleDictionary":1,"replacements":[{"spoken":"codex","written":"Codex"}],"snippets":[{"trigger":"site","expansion":"https://openramble.org"}]}
        """
        let encoded = Data(json.utf8)
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let url = try XCTUnwrap(URL(string: "openramble://dictionary?v=1&j=\(encoded)"))

        let decoded = try DictionarySyncLink.decode(url)
        XCTAssertEqual(decoded.replacements.count, 1)
        XCTAssertEqual(decoded.replacements[0].written, "Codex")
        XCTAssertEqual(decoded.snippets.count, 1)
        XCTAssertEqual(decoded.snippets[0].expansion, "https://openramble.org")
    }

    func testStandardRFC1950ZlibPayloadDecodes() throws {
        // Python zlib.compress(b'{"openRambleDictionary":1,"replacements":[{"spoken":"wai","written":"WaiWai"}]}')
        let json = #"{"openRambleDictionary":1,"replacements":[{"spoken":"wai","written":"WaiWai"}]}"#
        let raw = Data(json.utf8)
        let deflated = try (raw as NSData).compressed(using: .zlib) as Data
        // Wrap raw deflate in a standard RFC 1950 zlib envelope (0x78 0x9c + payload + 4-byte checksum)
        var wrapped = Data([0x78, 0x9C])
        wrapped.append(deflated)
        wrapped.append(contentsOf: [0x00, 0x00, 0x00, 0x00])
        let b64 = wrapped
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let url = try XCTUnwrap(URL(string: "openramble://dictionary?v=1&z=\(b64)"))

        let decoded = try DictionarySyncLink.decode(url)
        XCTAssertEqual(decoded.replacements.map(\.written), ["WaiWai"])
    }

    func testForeignURLIsRejected() {
        let other = URL(string: "openramble://keyboard-dictate")!
        XCTAssertFalse(DictionarySyncLink.isDictionaryURL(other))
        XCTAssertThrowsError(try DictionarySyncLink.decode(other)) { error in
            XCTAssertEqual(error as? DictionarySyncLink.SyncLinkError, .notADictionaryLink)
        }
    }

    func testNewerLinkVersionIsRefusedPolitely() throws {
        let url = try XCTUnwrap(URL(string: "openramble://dictionary?v=99&j=e30"))
        XCTAssertThrowsError(try DictionarySyncLink.decode(url)) { error in
            XCTAssertEqual(error as? DictionarySyncLink.SyncLinkError, .newerVersion(99))
        }
    }

    func testCorruptPayloadReportsInvalidPayload() throws {
        let url = try XCTUnwrap(URL(string: "openramble://dictionary?v=1&z=not-valid-compressed-bytes"))
        XCTAssertThrowsError(try DictionarySyncLink.decode(url)) { error in
            XCTAssertEqual(error as? DictionarySyncLink.SyncLinkError, .invalidPayload)
        }
    }

    func testHandoffPayloadRoundTrips() throws {
        let replacements = [DictionaryReplacement(spoken: "openramble", written: "OpenRamble")]
        let snippets = [VoiceSnippet(trigger: "repo", expansion: "github.com/mikwiseman/openramble")]
        let data = try DictionarySyncLink.handoffPayload(replacements, snippets: snippets)
        let decoded = try DictionarySyncLink.decodeHandoffPayload(data)
        XCTAssertEqual(decoded.replacements.map(\.written), ["OpenRamble"])
        XCTAssertEqual(decoded.snippets.map(\.trigger), ["repo"])
    }
}
