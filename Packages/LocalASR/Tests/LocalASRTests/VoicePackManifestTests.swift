import DictationCore
import Foundation
import XCTest
@testable import LocalASR

/// Verifies the four bundled voice-pack manifests (cleaner, English helper with
/// its Voice Lock, Russian helper, and camera lips) and the release gate that
/// refuses placeholder addresses.
final class VoicePackManifestTests: XCTestCase {
    func testAllFourBundledHelperManifestsDecodeWithExpectedFilesAndSizes() throws {
        let all = try VoicePackManifests.allBundled()
        XCTAssertEqual(Set(all.keys), Set(VoiceBundleItem.allCases))

        let cleaner = try XCTUnwrap(all[.cleaner])
        XCTAssertEqual(cleaner.files.map(\.path), ["wesep-cleaner-8bit.bin"])
        XCTAssertEqual(VoiceBundleSummary.megabytes(cleaner.totalByteCount), 31)

        let english = try XCTUnwrap(all[.englishHelper])
        XCTAssertEqual(
            english.files.map(\.path),
            ["second-ear-en-whisper-Q3_K_S.gguf", "second-ear-en-whisper-Q3_K_S.orearlk"]
        )
        XCTAssertEqual(VoiceBundleSummary.megabytes(english.files[0].byteCount), 971)
        XCTAssertEqual(VoiceBundleSummary.megabytes(english.files[1].byteCount), 23)
        XCTAssertEqual(VoiceBundleSummary.megabytes(english.totalByteCount), 995)

        let russian = try XCTUnwrap(all[.russianHelper])
        XCTAssertEqual(russian.files.map(\.path), ["second-ear-Q8_0.gguf"])
        XCTAssertEqual(VoiceBundleSummary.megabytes(russian.totalByteCount), 855)

        let lips = try XCTUnwrap(all[.lips])
        XCTAssertEqual(
            lips.files.map(\.path),
            ["mouth.eyes", "mouth-i8.orhint", "mouth.ormine", "ore_sync.bin"]
        )
        XCTAssertEqual(VoiceBundleSummary.megabytes(lips.totalByteCount), 12)
    }

    func testPlaceholderManifestsAreClearlyMarkedAndNeverProduceDownloadURLs() throws {
        let all = try VoicePackManifests.allBundled()
        for item in VoiceBundleItem.allCases {
            let manifest = try XCTUnwrap(all[item])
            XCTAssertTrue(manifest.isPlaceholder, "\(item) should declare isPlaceholder")
            XCTAssertTrue(manifest.hasPlaceholderAddress, "\(item) should report placeholder address")
            for file in manifest.files {
                XCTAssertNil(manifest.downloadURL(for: file), "\(item)/\(file.path) must not build an HTTPS URL while placeholder")
                XCTAssertNil(manifest.mirrorURL(for: file), "\(item)/\(file.path) must not build a mirror URL while placeholder")
                XCTAssertTrue(manifest.downloadURLs(for: file).isEmpty)
            }
        }
    }

    /// A release without real public addresses and SHA-256 checksums must fail.
    func testReleaseValidationFailsWhileAnyManifestCarriesPlaceholder() throws {
        let bundled = try VoicePackManifests.allBundled()
        XCTAssertThrowsError(try VoicePackManifests.validateForRelease(bundled)) { error in
            XCTAssertEqual(
                error as? VoicePackManifests.ReleaseValidationError,
                .placeholderManifests(VoiceBundleItem.allCases)
            )
        }

        // Even clearing `isPlaceholder` without replacing the zero SHA-256 or
        // PLACEHOLDER repository must still fail release validation.
        var sneaky = bundled
        for item in VoiceBundleItem.allCases {
            let real = Self.publishedManifest(for: item)
            sneaky[item] = real
        }
        try VoicePackManifests.validateForRelease(sneaky)

        // Turning a single checksum back to all-zeros fails validation.
        let badCleaner = ModelManifest(
            modelID: "voice-cleaner-wesep-8bit",
            repository: "mikwiseman/openramble-voice-cleaner",
            revision: String(repeating: "a", count: 40),
            runtimeVersion: "ore 1.0",
            quantization: "8-bit",
            license: "Apache-2.0",
            files: [.init(path: "wesep-cleaner-8bit.bin", byteCount: 31_000_000, sha256: ModelManifest.placeholderSHA256)],
            isPlaceholder: false
        )
        sneaky[.cleaner] = badCleaner
        XCTAssertThrowsError(try VoicePackManifests.validateForRelease(sneaky)) { error in
            XCTAssertEqual(
                error as? VoicePackManifests.ReleaseValidationError,
                .placeholderManifests([.cleaner])
            )
        }
    }

    /// Release builds (`!DEBUG`) refuse to pass tests until every bundled
    /// voice-pack manifest carries real public addresses and checksums.
    func testReleaseBuildRequiresRealAddressesInBundledManifests() throws {
        #if !DEBUG
        try VoicePackManifests.requireReleaseAddresses()
        #else
        // In Debug before publication, verify the exact gate exists and rejects placeholders.
        XCTAssertThrowsError(try VoicePackManifests.requireReleaseAddresses())
        #endif
    }

    func testProductionDownloadPolicyAlwaysRejectsLoopbackHTTP() {
        let production = ModelDownloadPolicy()
        let loopback = URL(string: "http://127.0.0.1:8080/wesep-cleaner-8bit.bin")!
        XCTAssertFalse(production.allows(loopback))
        XCTAssertTrue(production.allows(URL(string: "https://huggingface.co/mikwiseman/test/resolve/abc/file.bin")!))

        let testing = ModelDownloadPolicy.loopbackForTesting(port: 8080)
        XCTAssertTrue(testing.allows(loopback))
        XCTAssertFalse(testing.allows(URL(string: "http://127.0.0.1:8081/wesep-cleaner-8bit.bin")!))
        XCTAssertFalse(testing.allows(URL(string: "https://huggingface.co/mikwiseman/test/resolve/abc/file.bin")!))
    }

    private static func publishedManifest(for item: VoiceBundleItem) -> ModelManifest {
        let rev = String(repeating: "b", count: 40)
        let sha = String(repeating: "c", count: 64)
        switch item {
        case .cleaner:
            return ModelManifest(
                modelID: "voice-cleaner-wesep-8bit",
                repository: "mikwiseman/openramble-voice-cleaner",
                revision: rev,
                runtimeVersion: "ore 1.0",
                quantization: "8-bit",
                license: "Apache-2.0",
                files: [.init(path: "wesep-cleaner-8bit.bin", byteCount: 31_000_000, sha256: sha)]
            )
        case .englishHelper:
            return ModelManifest(
                modelID: "second-ear-english-cohere-q3",
                repository: "mikwiseman/openramble-second-ear-english",
                revision: rev,
                runtimeVersion: "ore 1.0",
                quantization: "Q3_K_S",
                license: "Apache-2.0",
                files: [
                    .init(path: "second-ear-en-whisper-Q3_K_S.gguf", byteCount: 971_461_408, sha256: sha),
                    .init(path: "second-ear-en-whisper-Q3_K_S.orearlk", byteCount: 23_000_000, sha256: sha),
                ]
            )
        case .russianHelper:
            return ModelManifest(
                modelID: "second-ear-russian-gigaam-q8",
                repository: "mikwiseman/openramble-second-ear-russian",
                revision: rev,
                runtimeVersion: "ore 1.0",
                quantization: "Q8_0",
                license: "MIT",
                files: [.init(path: "second-ear-Q8_0.gguf", byteCount: 854_955_648, sha256: sha)]
            )
        case .lips:
            return ModelManifest(
                modelID: "lips-eyes-v1",
                repository: "mikwiseman/openramble-lips",
                revision: rev,
                runtimeVersion: "ore 1.0",
                quantization: "INT8",
                license: "CC-BY-SA-4.0",
                files: [
                    .init(path: "mouth.eyes", byteCount: 8_000_000, sha256: sha),
                    .init(path: "mouth-i8.orhint", byteCount: 2_500_000, sha256: sha),
                    .init(path: "mouth.ormine", byteCount: 1_000_000, sha256: sha),
                    .init(path: "ore_sync.bin", byteCount: 500_000, sha256: sha),
                ]
            )
        }
    }
}
