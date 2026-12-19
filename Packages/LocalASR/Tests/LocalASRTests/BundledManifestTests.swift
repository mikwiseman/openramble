import CryptoKit
import Foundation
import XCTest
@testable import LocalASR

/// Checks the real manifest that will go to the user.
///
/// These guard data rather than code: if the generator one day produces the
/// wrong file set, or points at a different revision, the build should fail
/// here rather than on someone's Mac after a large download.
final class BundledManifestTests: XCTestCase {
    func testBundledManifestIsValid() throws {
        // Parsing at all means every decoder check passed: a full-length
        // revision, non-zero sizes, well-formed checksums, safe paths.
        let manifest = try ModelManifest.bundled()

        XCTAssertEqual(manifest.modelID, "openramble-voice-v5-2-gguf")
        XCTAssertEqual(manifest.repository, "mikwiseman/openramble-voice-v5-gguf")
        XCTAssertEqual(manifest.revision, "d3ba8890f6c36dd8a49a5481a740137e6cac33af")
        XCTAssertEqual(manifest.runtimeVersion, "ore 1.0")
        #if os(iOS)
        XCTAssertEqual(manifest.quantization, "Q4_plus_top8")
        #else
        XCTAssertEqual(manifest.quantization, "Q8_0")
        #endif
        // OpenRamble Voice v5.2 is fine-tuned from Moondream's Parakeet Ultra
        // (based on NVIDIA's Parakeet TDT 0.6B v3), and attribution is a licence
        // condition rather than a courtesy.
        XCTAssertEqual(manifest.license, "CC-BY-4.0")

        // Voice v5.2 ships directly from its pinned Hugging Face commit with no
        // earlier packaging to alias.
        XCTAssertNil(try ModelManifest.bundledEquivalentCurrent())

        // The model it replaced stays readable, so a Mac that holds it keeps
        // dictating until the new one verifies.
        let previous = try XCTUnwrap(try ModelManifest.bundledPrevious())
        XCTAssertEqual(previous.modelID, "openramble-voice-v5-gguf")
        XCTAssertEqual(previous.revision, "69945daa93523cc4b9fef3c1ef3be64fad6e7467")
        XCTAssertEqual(manifest.displayName, "OpenRamble Voice v5.2")
        XCTAssertEqual(previous.displayName, "OpenRamble Voice v5")
    }

    func testBundledIOSManifestIsValid() throws {
        let manifest = try ModelManifest.bundledIOS()
        XCTAssertEqual(manifest.modelID, "openramble-voice-v5-2-gguf")
        XCTAssertEqual(manifest.repository, "mikwiseman/openramble-voice-v5-gguf")
        XCTAssertEqual(manifest.revision, "d3ba8890f6c36dd8a49a5481a740137e6cac33af")
        XCTAssertEqual(manifest.runtimeVersion, "ore 1.0")
        XCTAssertEqual(manifest.quantization, "Q4_plus_top8")
        XCTAssertEqual(manifest.license, "CC-BY-4.0")
        XCTAssertEqual(manifest.files.map(\.path), ["openramble-voice-v5.2-Q4_plus_top8.gguf"])
        let megabytes = Double(manifest.totalByteCount) / 1_000_000
        XCTAssertGreaterThan(megabytes, 650, "suspiciously small for Q4_plus_top8: \(megabytes) MB")
        XCTAssertLessThan(megabytes, 800, "suspiciously large for Q4_plus_top8: \(megabytes) MB")
    }

    /// One file, not a directory tree.
    ///
    /// The Core ML engine needed four compiled bundles and a vocabulary file,
    /// each a directory of weights and metadata, and most of the install
    /// machinery exists because of that shape. A GGUF is a single file, and
    /// this test is what keeps a future manifest from quietly reintroducing
    /// the old complexity.
    func testTheModelIsExactlyOneFile() throws {
        let manifest = try ModelManifest.bundled()
        #if os(iOS)
        XCTAssertEqual(manifest.files.map(\.path), ["openramble-voice-v5.2-Q4_plus_top8.gguf"])
        #else
        XCTAssertEqual(manifest.files.map(\.path), ["openramble-voice-v5.2-Q8_0.gguf"])
        #endif
    }

    /// The published size, pinned.
    ///
    /// Desktop ships 42L Q8_0 (~1,166 MB) and mobile ships Q4_plus_top8 (~720 MB).
    /// Selecting a different quantization is a decision with quality and
    /// memory consequences, and it should never happen by a manifest edit
    /// nobody noticed.
    func testDownloadSizeMatchesTheChosenQuantization() throws {
        let manifest = try ModelManifest.bundled()
        let megabytes = Double(manifest.totalByteCount) / 1_000_000

        #if os(iOS)
        XCTAssertGreaterThan(megabytes, 650, "suspiciously small for Q4_plus_top8: \(megabytes) MB")
        XCTAssertLessThan(megabytes, 800, "suspiciously large for Q4_plus_top8: \(megabytes) MB")
        #else
        XCTAssertGreaterThan(megabytes, 1100, "suspiciously small for 42L Q8_0: \(megabytes) MB")
        XCTAssertLessThan(megabytes, 1250, "suspiciously large for 42L Q8_0: \(megabytes) MB")
        #endif
    }

    func testEveryFileHasDistinctPathAndReachableURL() throws {
        let manifest = try ModelManifest.bundled()
        let paths = manifest.files.map(\.path)

        XCTAssertEqual(Set(paths).count, paths.count, "the manifest repeats a path")

        for file in manifest.files {
            let url = try XCTUnwrap(manifest.downloadURL(for: file), "no address for \(file.path)")
            XCTAssertEqual(url.scheme, "https")
            XCTAssertEqual(url.host, "huggingface.co")
        }
    }

    func testBundledPreviousIOSManifestsAreValid() throws {
        let previous = try ModelManifest.bundledPreviousIOS()
        XCTAssertGreaterThanOrEqual(previous.count, 3, "expected v5.1, v4, and v3 mobile fallback manifests")

        let v51 = previous[0]
        XCTAssertEqual(v51.modelID, "openramble-voice-v5-gguf")
        XCTAssertEqual(v51.revision, "69945daa93523cc4b9fef3c1ef3be64fad6e7467")
        XCTAssertEqual(v51.quantization, "Q4_plus_heads")
        XCTAssertEqual(v51.files.map(\.path), ["openramble-voice-v5-Q4_plus_heads.gguf"])
        XCTAssertEqual(v51.totalByteCount, 489_487_844)
        XCTAssertEqual(
            v51.files.first?.sha256,
            "c1e8dc0924f70dc02f5415dea425768e016f6bb84c35df73585b6d7382cba0c4"
        )

        let v4 = try XCTUnwrap(previous.first { $0.modelID == "openramble-voice-v4-gguf" })
        XCTAssertEqual(v4.files.map(\.path), ["openramble-voice-v4-Q4_K_M.gguf"])
        XCTAssertEqual(v4.totalByteCount, 486_280_128)
        XCTAssertEqual(
            v4.files.first?.sha256,
            "3240900aabc788f2bce0fa789c3719141a5fc238bc999eb5b89c00d5528e728d"
        )

        // decodeList also accepts a single manifest object cleanly.
        let singleData = try JSONEncoder().encode(v51)
        XCTAssertEqual(try ModelManifest.decodeList(from: singleData), [v51])

        // macOS bundledPrevious() must continue returning desktop Q8_0 unchanged.
        #if !os(iOS)
        let desktopPrevious = try XCTUnwrap(try ModelManifest.bundledPrevious())
        XCTAssertEqual(desktopPrevious.quantization, "Q8_0")
        XCTAssertEqual(desktopPrevious.files.map(\.path), ["openramble-voice-v5-Q8_0.gguf"])
        XCTAssertEqual(desktopPrevious.totalByteCount, 894_238_180)
        #endif
    }

    func testReadyEngineDirectoryPrefersCurrentAndFallsBackToVerifiedPrevious() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appending(path: "ready-dir-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let v51Bytes = Data("GGUF-v51-mobile-weights".utf8)
        let v52Bytes = Data("GGUF-v52-mobile-weights-newer".utf8)
        let v51Sha = SHA256.hash(data: v51Bytes).map { String(format: "%02x", $0) }.joined()
        let v52Sha = SHA256.hash(data: v52Bytes).map { String(format: "%02x", $0) }.joined()

        let v51 = ModelManifest(
            modelID: "openramble-voice-v5-gguf",
            repository: "mikwiseman/openramble-voice-v5-gguf",
            revision: String(repeating: "1", count: 40),
            runtimeVersion: "ore 1.0",
            quantization: "Q4_plus_heads",
            license: "CC-BY-4.0",
            files: [.init(path: "openramble-voice-v5-Q4_plus_heads.gguf", byteCount: Int64(v51Bytes.count), sha256: v51Sha)]
        )
        let v52 = ModelManifest(
            modelID: "openramble-voice-v5-2-gguf",
            repository: "mikwiseman/openramble-voice-v5-gguf",
            revision: String(repeating: "2", count: 40),
            runtimeVersion: "ore 1.0",
            quantization: "Q4_plus_top8",
            license: "CC-BY-4.0",
            files: [.init(path: "openramble-voice-v5.2-Q4_plus_top8.gguf", byteCount: Int64(v52Bytes.count), sha256: v52Sha)]
        )

        func install(_ manifest: ModelManifest, bytes: Data, markerRevision: String? = nil) throws -> ModelInstallLayout {
            let layout = try ModelInstallLayout(manifest: manifest, root: root)
            try FileManager.default.createDirectory(at: layout.engineDirectory, withIntermediateDirectories: true)
            let target = try layout.destination(for: manifest.files[0], inside: layout.engineDirectory)
            try bytes.write(to: target)
            let marker = ModelReadyMarker(
                revision: markerRevision ?? manifest.revision,
                runtimeVersion: manifest.runtimeVersion,
                fileCount: manifest.files.count,
                totalByteCount: manifest.totalByteCount,
                verifiedAt: Date()
            )
            try JSONEncoder().encode(marker).write(to: layout.readyMarker)
            return layout
        }

        // 1. Nothing installed -> nil.
        XCTAssertNil(ModelInstallLayout.readyEngineDirectory(manifests: [v52, v51], root: root))

        // 2. Truncated v5.1 -> rejected.
        _ = try install(v51, bytes: Data("GGUF-short".utf8))
        XCTAssertNil(ModelInstallLayout.readyEngineDirectory(manifests: [v52, v51], root: root))

        // 3. Same-size zeroed/corrupt GGUF header -> rejected.
        _ = try install(v51, bytes: Data(repeating: 0, count: v51Bytes.count))
        XCTAssertNil(ModelInstallLayout.readyEngineDirectory(manifests: [v52, v51], root: root))

        // 4. Mismatched marker revision -> rejected.
        _ = try install(v51, bytes: v51Bytes, markerRevision: String(repeating: "f", count: 40))
        XCTAssertNil(ModelInstallLayout.readyEngineDirectory(manifests: [v52, v51], root: root))

        // 5. Valid v5.1 installed -> falls back offline to v5.1.
        let v51Layout = try install(v51, bytes: v51Bytes)
        XCTAssertEqual(
            ModelInstallLayout.readyEngineDirectory(manifests: [v52, v51], root: root),
            v51Layout.engineDirectory
        )

        // 6. Both v5.1 and v5.2 installed -> prefers v5.2.
        let v52Layout = try install(v52, bytes: v52Bytes)
        XCTAssertEqual(
            ModelInstallLayout.readyEngineDirectory(manifests: [v52, v51], root: root),
            v52Layout.engineDirectory
        )
    }

    func testBundledDiarizationManifestIsValid() throws {
        let manifest = try ModelManifest.bundledDiarization()
        XCTAssertEqual(manifest.modelID, "speaker-diarization-coreml")
        XCTAssertEqual(manifest.repository, "FluidInference/speaker-diarization-coreml")
        XCTAssertEqual(manifest.revision, "7eab74f3463c736418d0eb10296261ae581146c9")
        XCTAssertEqual(manifest.files.count, 10)
        XCTAssertEqual(manifest.totalByteCount, 13_720_676)
        for file in manifest.files {
            let url = try XCTUnwrap(manifest.downloadURL(for: file))
            XCTAssertEqual(url.scheme, "https")
            XCTAssertEqual(url.host, "huggingface.co")
        }
    }
}
