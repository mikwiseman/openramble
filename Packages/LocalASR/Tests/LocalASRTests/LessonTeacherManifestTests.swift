import LocalASR
import XCTest

/// What "Learn my voice" downloads, once and only when it is asked for.
final class LessonTeacherManifestTests: XCTestCase {
    func testTheBundledTeacherIsValidAndItsOwnDownload() throws {
        let teacher = try ModelManifest.bundledLessonTeacher()

        XCTAssertEqual(teacher.repository, "enconvo/thewhisper-large-v3-turbo-8bit-mlx")
        XCTAssertEqual(teacher.revision, "7f32519e6f6ffb9314426ee3c8efc2557dad94b9")
        // TheStage AI's version of OpenAI's Whisper; attribution is a licence
        // condition.
        XCTAssertEqual(teacher.license, "CC-BY-4.0")
        XCTAssertTrue(teacher.files.map(\.path).contains("weights.safetensors"))
        XCTAssertTrue(teacher.files.map(\.path).contains("config.json"))
        XCTAssertTrue(teacher.files.map(\.path).contains("tokenizer.json"))
        XCTAssertEqual(teacher.totalByteCount, 868_053_655)

        // It never shares a folder with a model that recognizes, and none with
        // the versions a lesson makes.
        let root = URL(fileURLWithPath: "/models", isDirectory: true)
        let folder = try ModelInstallLayout(manifest: teacher, root: root).modelDirectory
        for other in [try ModelManifest.bundled(), try ModelManifest.bundledHebrew(), try ModelManifest.bundledDiarization()] {
            XCTAssertNotEqual(folder, try ModelInstallLayout(manifest: other, root: root).modelDirectory)
        }
        XCTAssertNotEqual(teacher.modelID, "Personal")
    }

    func testThePackOfOtherVoicesIsOptional() throws {
        guard let company = try ModelManifest.bundledLessonCompany() else { return }
        XCTAssertNotEqual(company.modelID, try ModelManifest.bundledLessonTeacher().modelID)
    }
}
