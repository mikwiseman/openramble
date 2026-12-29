import LocalASR
import XCTest

/// What "Learn from my dictations" downloads, once and only when it is asked for.
final class LessonTeacherManifestTests: XCTestCase {
    func testTheBundledTeacherIsValidAndItsOwnDownload() throws {
        let teacher = try ModelManifest.bundledLessonTeacher()

        XCTAssertEqual(teacher.repository, "enconvo/thewhisper-large-v3-turbo-8bit-mlx")
        XCTAssertEqual(teacher.revision, "7f32519e6f6ffb9314426ee3c8efc2557dad94b9")
        // TheStage AI's version of OpenAI's Whisper; attribution is a licence
        // condition.
        XCTAssertEqual(teacher.license, "CC-BY-4.0")
        // `Teacher.files` in Packages/LessonHelper. The repository has more; nothing reads them.
        XCTAssertEqual(teacher.files.map(\.path), ["config.json", "vocab.json", "weights.safetensors"])
        XCTAssertEqual(teacher.totalByteCount, 864_697_691)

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
