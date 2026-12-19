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
