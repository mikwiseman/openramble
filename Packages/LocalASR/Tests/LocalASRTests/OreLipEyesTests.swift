#if os(macOS)
import DictationCore
import Foundation
import ORE
import XCTest
@testable import LocalASR

/// What the reader's eyes make of a film, for a lesson of the lips.
final class OreLipEyesTests: XCTestCase {
    private var folder: URL!
    private var path: LipReadingPolicy.LocalModelPath!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "lip-eyes-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "lips.gguf", directoryHint: .notDirectory)
        try SyntheticFlareGGUF.build().write(to: file)
        path = try XCTUnwrap(LipReadingPolicy.LocalModelPath(file.path))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    /// The reader goes on from these numbers as it does from the pictures.
    func testTheNumbersStandForThePictures() async throws {
        let film = OreLipsReaderTests.makeCrops(frameCount: 7), eyes = OreLipEyes(modelPath: path)
        let looked = await eyes.look(at: film)
        let rows = try XCTUnwrap(looked)
        XCTAssertEqual(rows.numbers.count, 7 * rows.width)
        XCTAssertTrue(rows.numbers.allSatisfy(\.isFinite) && rows.numbers.contains { $0 != 0 })

        let model = try XCTUnwrap(ore_lips_model_open(path.path, nil))
        defer { ore_lips_model_close(model) }
        let session = try XCTUnwrap(ore_lips_open(model, 0))
        defer { ore_lips_close(session) }
        XCTAssertEqual(rows.reader, ore_lips_model_mark(model))
        XCTAssertEqual(rows.width, Int(ore_lips_model_dim(model)))
        var fromPictures = [Float](repeating: 0, count: 7 * rows.width), fromRows = fromPictures
        XCTAssertEqual(ore_lips_encode(session, film.lip, film.face, 7, &fromPictures), ORE_OK)
        XCTAssertEqual(ore_lips_encode_rows(session, rows.numbers, 7, &fromRows), ORE_OK)
        XCTAssertEqual(fromPictures, fromRows)
    }

    func testItOpensAgainAfterARestAndSaysNothingWithoutAFileOrAFilm() async throws {
        let film = OreLipsReaderTests.makeCrops(frameCount: 4), eyes = OreLipEyes(modelPath: path)
        let first = await eyes.look(at: film)
        eyes.rest()
        let again = await eyes.look(at: film)
        XCTAssertNotNil(first)
        XCTAssertEqual(first, again)
        let none = await eyes.look(at: LipCropSequence(frameCount: 0, lip: [], face: [], faceSeen: [], firstFrameTimestamp: 0))
        XCTAssertNil(none)
        let missing = OreLipEyes(modelPath: try XCTUnwrap(LipReadingPolicy.LocalModelPath(folder.appending(path: "none.gguf").path)))
        let nothing = await missing.look(at: film)
        XCTAssertNil(nothing)
    }

    /// Whose lips they are: the words with the film, and with nothing to see.
    func testTheWordsAreLaidBesideTheFilmAndBesideABlackPicture() async throws {
        let film = OreLipsReaderTests.makeCrops(frameCount: 9), eyes = OreLipEyes(modelPath: path)
        let asked = await eyes.look(at: film, hearing: "the cat")
        let told = try XCTUnwrap(asked)
        let rows = await eyes.look(at: film)
        XCTAssertEqual(told.rows, rows, "the same numbers that a lesson takes")
        XCTAssertTrue(told.seen.isFinite && told.blind.isFinite && told.seen <= 0 && told.blind <= 0)
        XCTAssertNotEqual(told.seen, told.blind)

        let black = [UInt8](repeating: 0, count: film.lip.count)
        let nothing = LipCropSequence(frameCount: 9, lip: black, face: black, faceSeen: film.faceSeen, firstFrameTimestamp: 0)
        let blind = await eyes.look(at: nothing, hearing: "the cat")
        XCTAssertEqual(try XCTUnwrap(blind).seen, told.blind)
        eyes.rest()
        let again = await eyes.look(at: film, hearing: "the cat")
        XCTAssertEqual(again, told)
        let silent = await eyes.look(at: film, hearing: " ")
        XCTAssertNil(silent)
    }
}
#endif
