import DictationCore
import XCTest
@testable import LocalASR

/// What there is for each language, and which Mac may have it.
final class SecondEarModelTests: XCTestCase {
    func testEveryLanguageHasAtMostOneAndKnowsItsFiles() {
        let models = SecondEarModel.all()
        XCTAssertEqual(Set(models.map(\.language)).count, models.count)
        for model in models {
            XCTAssertFalse(model.files.isEmpty, "\(model.language)")
            // Every primary GGUF file in the manifest must be one of the files
            // it was measured with, and any companion `.orearlk` Voice Lock
            // sidecar must share the GGUF's stem so the engine loads it beside it.
            let manifestFiles = model.manifest?.files ?? []
            let primary = model.manifest.flatMap(SecondEarModel.primaryModelFile(in:))
            for file in manifestFiles {
                if file.path.hasSuffix(".orearlk") {
                    let expectedStem = primary.map {
                        URL(fileURLWithPath: $0.path).deletingPathExtension().lastPathComponent
                    }
                    XCTAssertEqual(
                        URL(fileURLWithPath: file.path).deletingPathExtension().lastPathComponent,
                        expectedStem,
                        "\(model.language): \(file.path) must match primary model stem"
                    )
                } else {
                    XCTAssertTrue(model.files.contains(file), "\(model.language): \(file.path)")
                }
            }
        }
    }

    /// Ramble's own engine reads the one for English, so every Mac app has it,
    /// built with transcribe.cpp or without. An Intel Mac has none.
    func testEnglishNeedsNoOtherLibrary() {
        let languages = SecondEarModel.all().map(\.language)
        XCTAssertTrue(languages.contains(.russian))
        #if os(macOS)
        #if arch(arm64)
        XCTAssertTrue(languages.contains(.english))
        #else
        XCTAssertFalse(languages.contains(.english))
        #endif
        #endif
    }

    func testAMacNeedsRoomForIt() throws {
        XCTAssertFalse(SecondEarModel.isPossible(memory: 8 << 30))
        XCTAssertFalse(SecondEarModel.mayStayOpenTogether(memory: 16 << 30))
        XCTAssertTrue(SecondEarModel.mayStayOpenTogether(memory: 24 << 30))
        #if arch(arm64)
        XCTAssertTrue(SecondEarModel.isPossible(memory: 16 << 30))
        #else
        XCTAssertFalse(SecondEarModel.isPossible(memory: 64 << 30))
        #endif
    }
}
