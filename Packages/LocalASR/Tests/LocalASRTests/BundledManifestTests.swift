import XCTest
@testable import LocalASR

/// Checks the real manifest that will go to the user.
///
/// These guard data rather than code: if the generator one day produces the
/// wrong file set, or points at a different revision, the build should fail
/// here rather than on someone's Mac after a 486 MB download.
final class BundledManifestTests: XCTestCase {
    func testBundledManifestIsValid() throws {
        // Parsing at all means every decoder check passed: a full-length
        // revision, non-zero sizes, well-formed checksums, safe paths.
        let manifest = try ModelManifest.bundled()

        XCTAssertEqual(manifest.modelID, "openramble-voice-v3-gguf")
        XCTAssertEqual(manifest.repository, "mikwiseman/openramble-voice-v3-gguf")
        XCTAssertEqual(manifest.revision, "9015ceba6c82d1963692cb0c86e3eed13a3c0592")
        XCTAssertEqual(manifest.runtimeVersion, "transcribe.cpp 0.4.1")
        XCTAssertEqual(manifest.quantization, "Q4_K_M")
        // OpenRamble Voice v3 is fine-tuned from Moondream's Parakeet Ultra
        // (based on NVIDIA's Parakeet TDT 0.6B v3), and attribution is a licence
        // condition rather than a courtesy.
        XCTAssertEqual(manifest.license, "CC-BY-4.0")

        // Existing 0.52.0–0.53.2 installs with identical Voice v3 tensor weights
        // stay ready without a forced re-download.
        let equivalent = try XCTUnwrap(try ModelManifest.bundledEquivalentCurrent())
        XCTAssertEqual(equivalent.modelID, "openramble-voice-v3-gguf")
        XCTAssertEqual(equivalent.revision, "08b5323757a4626772606265d04564639a031084")
        XCTAssertEqual(equivalent.files.map(\.path), ["parakeet-ultra-Q4_K_M.gguf"])

        // The model it replaced stays readable, so a Mac that holds it keeps
        // dictating until the new one verifies.
        let previous = try XCTUnwrap(try ModelManifest.bundledPrevious())
        XCTAssertEqual(previous.modelID, "openramble-voice-v2-gguf")
        XCTAssertEqual(previous.revision, "cbc45afb7bb55f53cbfe27cba0ae0f1a3f58b858")
        XCTAssertEqual(manifest.displayName, "OpenRamble Voice v3")
        XCTAssertEqual(previous.displayName, "OpenRamble Voice v2")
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
        XCTAssertEqual(manifest.files.map(\.path), ["openramble-voice-v3-Q4_K_M.gguf"])
    }

    /// The published size, pinned.
    ///
    /// The repository also offers F32, F16, Q6_K, Q5_K_M and Q4_K_M builds of
    /// the same model. Selecting a different one is a decision with quality and
    /// memory consequences, and it should never happen by a manifest edit
    /// nobody noticed.
    func testDownloadSizeMatchesTheChosenQuantization() throws {
        let manifest = try ModelManifest.bundled()
        let megabytes = Double(manifest.totalByteCount) / 1_000_000

        // Q4_K_M was chosen over Q8_0 (740 MB) by a preregistered comparison:
        // research/model-upgrade-2026-10, H11.
        XCTAssertGreaterThan(megabytes, 470, "suspiciously small for Q4_K_M: \(megabytes) MB")
        XCTAssertLessThan(megabytes, 500, "suspiciously large for Q4_K_M: \(megabytes) MB")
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
