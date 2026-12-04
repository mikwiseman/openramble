import DictationCore
import XCTest

final class DictionaryWordGroupTests: XCTestCase {
    func testGroupsVariantsUnderOneWrittenWordInFirstSeenOrder() {
        let entries = [
            DictionaryReplacement(spoken: "open ramble", written: "OpenRamble"),
            DictionaryReplacement(spoken: "вай комбинатор", written: "Wai Combinator"),
            DictionaryReplacement(spoken: "опен рамбл", written: "OpenRamble"),
            DictionaryReplacement(spoken: "вай комбинейтер", written: "Wai Combinator"),
            DictionaryReplacement(spoken: "вай комбинетр", written: "Wai Combinator"),
        ]

        let groups = DictionaryWordGroup.group(entries)

        XCTAssertEqual(groups.map(\.written), ["OpenRamble", "Wai Combinator"])
        XCTAssertEqual(groups[0].variants.map(\.spoken), ["open ramble", "опен рамбл"])
        XCTAssertEqual(
            groups[1].variants.map(\.spoken),
            ["вай комбинатор", "вай комбинейтер", "вай комбинетр"]
        )
    }

    func testSelfEntriesHideRedundantSpokenVariantCaseInsensitively() {
        let entries = [
            DictionaryReplacement(spoken: "Antigravity", written: "Antigravity"),
            DictionaryReplacement(spoken: "моспроект", written: "Моспроект", inflects: false),
            DictionaryReplacement(spoken: "RabotAI", written: "RabotAI"),
            DictionaryReplacement(spoken: "работ ай", written: "RabotAI"),
        ]

        let groups = DictionaryWordGroup.group(entries)

        XCTAssertEqual(groups.map(\.written), ["Antigravity", "Моспроект", "RabotAI"])
        XCTAssertTrue(groups[0].variants.isEmpty)
        XCTAssertTrue(groups[1].variants.isEmpty)
        XCTAssertEqual(groups[2].variants.map(\.spoken), ["работ ай"])
    }

    func testTextOnlyReflectsAllEntriesInGroup() {
        let textOnly = [
            DictionaryReplacement(spoken: "столи", written: "Stoli", noAcousticBoost: true),
        ]
        let mixed = [
            DictionaryReplacement(spoken: "столи", written: "Stoli", noAcousticBoost: true),
            DictionaryReplacement(spoken: "stoli", written: "Stoli", noAcousticBoost: false),
        ]

        XCTAssertTrue(DictionaryWordGroup.group(textOnly)[0].isTextOnly)
        XCTAssertFalse(DictionaryWordGroup.group(mixed)[0].isTextOnly)
    }
}
