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

        XCTAssertEqual(manifest.modelID, "openramble-voice-v5-gguf")
        XCTAssertEqual(manifest.repository, "mikwiseman/openramble-voice-v5-gguf")
        XCTAssertEqual(manifest.revision, "69945daa93523cc4b9fef3c1ef3be64fad6e7467")
        XCTAssertEqual(manifest.runtimeVersion, "ore 1.0")
        #if os(iOS)
        XCTAssertEqual(manifest.quantization, "Q4_plus_heads")
        #else
        XCTAssertEqual(manifest.quantization, "Q8_0")
        #endif
        // OpenRamble Voice v5 is fine-tuned from Moondream's Parakeet Ultra
        // (based on NVIDIA's Parakeet TDT 0.6B v3), and attribution is a licence
        // condition rather than a courtesy.
        XCTAssertEqual(manifest.license, "CC-BY-4.0")

        // Voice v5 ships directly from its pinned Hugging Face commit with no
        // earlier packaging to alias.
        XCTAssertNil(try ModelManifest.bundledEquivalentCurrent())

        // The model it replaced stays readable, so a Mac that holds it keeps
        // dictating until the new one verifies.
        let previous = try XCTUnwrap(try ModelManifest.bundledPrevious())
        XCTAssertEqual(previous.modelID, "openramble-voice-v4-gguf")
        XCTAssertEqual(previous.revision, "06d480a594c22ec6234c2b89b4ba62a7862016c7")
        XCTAssertEqual(manifest.displayName, "OpenRamble Voice v5")
        XCTAssertEqual(previous.displayName, "OpenRamble Voice v4")
    }

    func testBundledIOSManifestIsValid() throws {
        let url = try XCTUnwrap(
            Bundle.module.url(forResource: "model-manifest-ios", withExtension: "json"),
            "iOS Q4_plus_heads manifest must be bundled in LocalASR resources"
        )
        let manifest = try ModelManifest.decode(from: LocalFile.read(url))
        XCTAssertEqual(manifest.modelID, "openramble-voice-v5-gguf")
        XCTAssertEqual(manifest.repository, "mikwiseman/openramble-voice-v5-gguf")
        XCTAssertEqual(manifest.revision, "69945daa93523cc4b9fef3c1ef3be64fad6e7467")
        XCTAssertEqual(manifest.runtimeVersion, "ore 1.0")
        XCTAssertEqual(manifest.quantization, "Q4_plus_heads")
        XCTAssertEqual(manifest.license, "CC-BY-4.0")
        XCTAssertEqual(manifest.files.map(\.path), ["openramble-voice-v5-Q4_plus_heads.gguf"])
        let megabytes = Double(manifest.totalByteCount) / 1_000_000
        XCTAssertGreaterThan(megabytes, 470, "suspiciously small for Q4_plus_heads: \(megabytes) MB")
        XCTAssertLessThan(megabytes, 520, "suspiciously large for Q4_plus_heads: \(megabytes) MB")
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
        XCTAssertEqual(manifest.files.map(\.path), ["openramble-voice-v5-Q4_plus_heads.gguf"])
        #else
        XCTAssertEqual(manifest.files.map(\.path), ["openramble-voice-v5-Q8_0.gguf"])
        #endif
    }

    /// The published size, pinned.
    ///
    /// Desktop ships Q8_0 (~894 MB) and mobile ships Q4_plus_heads (~489 MB).
    /// Selecting a different quantization is a decision with quality and
    /// memory consequences, and it should never happen by a manifest edit
    /// nobody noticed.
    func testDownloadSizeMatchesTheChosenQuantization() throws {
        let manifest = try ModelManifest.bundled()
        let megabytes = Double(manifest.totalByteCount) / 1_000_000

        #if os(iOS)
        XCTAssertGreaterThan(megabytes, 470, "suspiciously small for Q4_plus_heads: \(megabytes) MB")
        XCTAssertLessThan(megabytes, 520, "suspiciously large for Q4_plus_heads: \(megabytes) MB")
        #else
        XCTAssertGreaterThan(megabytes, 850, "suspiciously small for Q8_0: \(megabytes) MB")
        XCTAssertLessThan(megabytes, 950, "suspiciously large for Q8_0: \(megabytes) MB")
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
