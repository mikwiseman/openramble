import DictationCore
import Foundation
import XCTest
@testable import LocalASR

/// Verifies the bundled voice-pack manifests (cleaner, English helper with its
/// Voice Lock, the two Russian helpers, camera lips, the lip reader, and the layers that see the lips)
/// and the release gate that refuses placeholder addresses.
final class VoicePackManifestTests: XCTestCase {
    func testAllBundledHelperManifestsDecodeWithExpectedFilesAndSizes() throws {
        let all = try VoicePackManifests.allBundled()
        XCTAssertEqual(Set(all.keys), Set(VoiceBundleItem.allCases))

        let cleaner = try XCTUnwrap(all[.cleaner])
        XCTAssertEqual(cleaner.files.map(\.path), ["wesep-cleaner-8bit.bin"])
        XCTAssertEqual(VoiceBundleSummary.megabytes(cleaner.totalByteCount), 31)
        // The one file that was measured. Any other is another cleaner.
        XCTAssertEqual(cleaner.files[0].byteCount, 31_445_576)
        XCTAssertEqual(cleaner.files[0].sha256, "00a84eae73e0c593208a0053f87f0d1855523b51dd943e214de84c593ed527b1")
        XCTAssertEqual(cleaner.repository, "mikwiseman/openramble-voice-cleaner")

        let english = try XCTUnwrap(all[.englishHelper])
        XCTAssertEqual(
            english.files.map(\.path),
            ["second-ear-en-whisper-Q3_K_S.gguf", "second-ear-en-whisper-Q3_K_S.orearlk"]
        )
        XCTAssertEqual(VoiceBundleSummary.megabytes(english.files[0].byteCount), 971)
        XCTAssertEqual(VoiceBundleSummary.megabytes(english.files[1].byteCount), 23)
        XCTAssertEqual(VoiceBundleSummary.megabytes(english.totalByteCount), 995)

        let russian = try XCTUnwrap(all[.russianHelper])
        XCTAssertEqual(russian.files.map(\.path), ["second-ear-Q8_0.gguf", OreLeadingEar.lesson])
        XCTAssertEqual(VoiceBundleSummary.megabytes(russian.totalByteCount), 867)

        let otherRussian = try XCTUnwrap(all[.otherRussianHelper])
        XCTAssertEqual(otherRussian.files.map(\.path), ["second-ear-ru-thewhisper-Q8_0.gguf"])
        XCTAssertEqual(VoiceBundleSummary.megabytes(otherRussian.totalByteCount), 886)
        XCTAssertEqual(otherRussian.license, "CC-BY-4.0")

        let lips = try XCTUnwrap(all[.lips])
        XCTAssertEqual(
            lips.files.map(\.path),
            ["mouth.eyes", "mouth-i8.orhint", "mouth.ormine", "ore_sync.bin"]
        )
        XCTAssertEqual(VoiceBundleSummary.megabytes(lips.totalByteCount), 12)

        // Shown before the download starts, and checked after it.
        let reader = try XCTUnwrap(all[.lipReader])
        XCTAssertEqual(reader.files.map(\.path), ["lips.gguf"])
        XCTAssertEqual(VoiceBundleSummary.megabytes(reader.totalByteCount), 430)
        XCTAssertEqual(reader.files[0].sha256, "5f5d13986d2175a6d869bb90d6fe9ac8bd08a7ddcbdb2fd598feb9f208aa61c2")
        XCTAssertEqual(reader.license, "MIT")

        // The one file that was taught beside that reader and that English model.
        let layers = try XCTUnwrap(all[.seeingLayers])
        XCTAssertEqual(layers.files.map(\.path), ["sees.ormouth"])
        XCTAssertEqual(layers.files[0].byteCount, 11_611_136)
        XCTAssertEqual(layers.files[0].sha256, "62c2fa32695ac00f93598bed76ce8f396dcc110889197233e6c32dce695362d8")
        XCTAssertEqual(layers.mirror?.releaseTag, "models-62c2fa32")
    }

    func testPlaceholderManifestsAreClearlyMarkedAndNeverProduceDownloadURLs() throws {
        let all = try VoicePackManifests.allBundled()
        for item in VoiceBundleItem.allCases where !VoicePackManifests.published.contains(item) {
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

    /// The models of the two languages are what people can download, each from one
    /// exact revision and with a second address. It fails until the files are
    /// uploaded and their revisions stand in the manifests.
    func testThePublishedModelsHaveTheirAddresses() throws {
        // The layers that see the lips join them once their file is uploaded. Nothing changes here then.
        XCTAssertEqual(
            VoicePackManifests.published.subtracting([.seeingLayers]),
            [.englishHelper, .russianHelper, .otherRussianHelper, .lipReader]
        )
        try VoicePackManifests.requireReleaseAddresses()
        let all = try VoicePackManifests.allBundled()
        for item in VoicePackManifests.published {
            let manifest = try XCTUnwrap(all[item])
            for file in manifest.files {
                XCTAssertEqual(manifest.downloadURLs(for: file).map(\.host), ["huggingface.co", "github.com"], file.path)
            }
        }
    }

    /// An item nobody meant to offer must keep its placeholder.
    func testAnUnpublishedItemWithAnAddressFailsTheRelease() throws {
        let offered: Set<VoiceBundleItem> = [.cleaner, .englishHelper, .russianHelper, .otherRussianHelper, .lipReader]
        var manifests = try VoicePackManifests.allBundled()
        for item in VoiceBundleItem.allCases {
            manifests[item] = offered.contains(item) ? Self.publishedManifest(for: item) : Self.waitingManifest(for: item)
        }
        try VoicePackManifests.validateForRelease(manifests, published: offered)
        for early in [VoiceBundleItem.lips, .seeingLayers] {
            var others = manifests
            others[early] = Self.publishedManifest(for: early)
            XCTAssertThrowsError(try VoicePackManifests.validateForRelease(others, published: offered)) { error in
                XCTAssertEqual(error as? VoicePackManifests.ReleaseValidationError, .offeredTooEarly([early]))
            }
            XCTAssertThrowsError(try VoicePackManifests.validateForRelease(manifests, published: offered.union([early]))) { error in
                XCTAssertEqual(error as? VoicePackManifests.ReleaseValidationError, .placeholderManifests([early]))
            }
        }
    }

    /// The layers that see the lips are finished and wait for their address: until then no Mac offers them, and
    /// with it every Mac does that has room for both models.
    func testTheSeeingLayersAreOfferedOnlyOnceTheyArePublished() async throws {
        var manifests = try VoicePackManifests.allBundled()
        let bundled = await Self.canDownloadLayers(manifests)
        XCTAssertEqual(bundled, VoicePackManifests.published.contains(.seeingLayers))

        manifests[.seeingLayers] = Self.waitingManifest(for: .seeingLayers)
        let waiting = await Self.canDownloadLayers(manifests)
        XCTAssertFalse(waiting)
        manifests[.seeingLayers] = Self.publishedManifest(for: .seeingLayers)
        for (isAppleSilicon, memory, isOffered) in [(true, UInt64(16) << 30, true), (true, 8 << 30, false), (false, 16 << 30, false)] {
            let offered = await Self.canDownloadLayers(manifests, isAppleSilicon: isAppleSilicon, memory: memory)
            XCTAssertEqual(offered, isOffered)
        }
    }

    private static func canDownloadLayers(
        _ manifests: [VoiceBundleItem: ModelManifest], isAppleSilicon: Bool = true, memory: UInt64 = 16 << 30
    ) async -> Bool {
        let store = VoicePackStore(
            modelsRoot: FileManager.default.temporaryDirectory.appending(path: "no-models-\(UUID().uuidString)"),
            manifests: manifests, downloader: URLSessionModelDownloader(), isAppleSilicon: isAppleSilicon, memory: memory
        )
        return await store.currentSnapshot().canDownload[.seeingLayers] == true
    }

    /// A release without real public addresses and SHA-256 checksums must fail.
    func testReleaseValidationFailsWhileAnyManifestCarriesPlaceholder() throws {
        let everything = Set(VoiceBundleItem.allCases)
        var bundled = try VoicePackManifests.allBundled()
        for item in everything where item != .lips { bundled[item] = Self.publishedManifest(for: item) }
        XCTAssertThrowsError(try VoicePackManifests.validateForRelease(bundled, published: everything)) { error in
            XCTAssertEqual(
                error as? VoicePackManifests.ReleaseValidationError,
                .placeholderManifests([.lips])
            )
        }

        // Even clearing `isPlaceholder` without replacing the zero SHA-256 or
        // PLACEHOLDER repository must still fail release validation.
        var sneaky = bundled
        for item in VoiceBundleItem.allCases {
            let real = Self.publishedManifest(for: item)
            sneaky[item] = real
        }
        try VoicePackManifests.validateForRelease(sneaky, published: everything)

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
        XCTAssertThrowsError(try VoicePackManifests.validateForRelease(sneaky, published: everything)) { error in
            XCTAssertEqual(
                error as? VoicePackManifests.ReleaseValidationError,
                .placeholderManifests([.cleaner])
            )
        }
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

    /// The same without an address.
    private static func waitingManifest(for item: VoiceBundleItem) -> ModelManifest {
        let real = publishedManifest(for: item)
        return ModelManifest(
            modelID: real.modelID, repository: real.repository, revision: ModelManifest.placeholderRevision,
            runtimeVersion: real.runtimeVersion, quantization: real.quantization, license: real.license,
            files: real.files, isPlaceholder: true
        )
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
                files: [
                    .init(path: "second-ear-Q8_0.gguf", byteCount: 854_955_648, sha256: sha),
                    .init(path: OreLeadingEar.lesson, byteCount: 11_858_112, sha256: sha),
                ]
            )
        case .otherRussianHelper:
            return ModelManifest(
                modelID: "second-ear-russian-thewhisper-q8",
                repository: "mikwiseman/openramble-second-ear-russian-thewhisper",
                revision: rev,
                runtimeVersion: "transcribe.cpp 0.6.0",
                quantization: "Q8_0",
                license: "CC-BY-4.0",
                files: [.init(path: "second-ear-ru-thewhisper-Q8_0.gguf", byteCount: 886_385_216, sha256: sha)]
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
        case .lipReader:
            return ModelManifest(
                modelID: "lip-reader-flare-large-q8",
                repository: "mikwiseman/openramble-lip-reader",
                revision: rev,
                runtimeVersion: "ore 1.0",
                quantization: "Q8_0",
                license: "MIT",
                files: [.init(path: "lips.gguf", byteCount: 429_905_088, sha256: sha)]
            )
        case .seeingLayers:
            return ModelManifest(
                modelID: "seeing-layers-en",
                repository: "mikwiseman/openramble-seeing-layers",
                revision: rev,
                runtimeVersion: "ore 1.0",
                quantization: "F16",
                license: "Apache-2.0",
                files: [.init(path: "sees.ormouth", byteCount: 11_611_136, sha256: sha)]
            )
        }
    }
}
