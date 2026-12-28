import DictationCore
import Foundation
import XCTest
@testable import LocalASR

/// How the speaker split cuts a recording into 10 s windows, and what that
/// does to one person speaking alone.
final class SpeakerDiarizerWindowTests: XCTestCase {
    // MARK: - Window plan

    private let second = CoreMLSpeakerDiarizer.sampleRate
    private let window = CoreMLSpeakerDiarizer.windowSamples

    func testLastWindowsVoiceIsReadFromTheClipsLastTenSecondsNotFromSilence() {
        let total = 23 * second + second / 2 // 23.5 s
        let windows = CoreMLSpeakerDiarizer.analysisWindows(totalSamples: total)

        // Segmentation keeps the 5 s hop and hears the last 8.5 s followed by
        // silence, so the end of speech stays where it is.
        XCTAssertEqual(windows.map(\.start), [0, 5 * second, 10 * second, 15 * second])
        XCTAssertEqual(windows.map(\.length), [window, window, window, 8 * second + second / 2])
        // The voice embedding of that last window reads 13.5-23.5 s: real
        // speech only.
        XCTAssertEqual(windows.map(\.embeddingStart), [0, 5 * second, 10 * second, total - window])
    }

    func testEvenLengthsAreUnchanged() {
        XCTAssertEqual(
            CoreMLSpeakerDiarizer.analysisWindows(totalSamples: 20 * second),
            [0, 5, 10].map { .init(start: $0 * second, length: window, embeddingStart: $0 * second) }
        )
    }

    func testOneSampleOverAWindowReadsItsVoiceFromTheLastTenSeconds() {
        XCTAssertEqual(
            CoreMLSpeakerDiarizer.analysisWindows(totalSamples: window + 1),
            [
                .init(start: 0, length: window, embeddingStart: 0),
                .init(start: 5 * second, length: 5 * second + 1, embeddingStart: 1),
            ]
        )
    }

    func testClipShorterThanOneWindowKeepsItsOnlyWindow() {
        XCTAssertEqual(
            CoreMLSpeakerDiarizer.analysisWindows(totalSamples: 4 * second),
            [.init(start: 0, length: 4 * second, embeddingStart: 0)]
        )
        XCTAssertEqual(CoreMLSpeakerDiarizer.analysisWindows(totalSamples: 0), [])
    }

    func testEveryLengthIsCoveredAndEveryEmbeddingReadsOnlyTheRecording() {
        for total in stride(from: 1, through: 61 * second, by: 997) {
            let windows = CoreMLSpeakerDiarizer.analysisWindows(totalSamples: total)
            let embeddingLength = min(window, total)
            XCTAssertEqual(windows.first?.start, 0, "\(total)")
            XCTAssertEqual(windows.last.map { $0.start + $0.length }, total, "\(total)")
            for (index, w) in windows.enumerated() {
                XCTAssertEqual(w.length, min(window, total - w.start), "\(total)")
                XCTAssertGreaterThanOrEqual(w.embeddingStart, 0, "\(total)")
                XCTAssertLessThanOrEqual(w.embeddingStart + embeddingLength, total, "\(total)")
                // The embedding hears all of the window's real audio.
                XCTAssertLessThanOrEqual(w.embeddingStart, w.start, "\(total)")
                XCTAssertLessThanOrEqual(w.start + w.length, w.embeddingStart + embeddingLength, "\(total)")
                if index > 0 {
                    XCTAssertEqual(w.start, windows[index - 1].start + CoreMLSpeakerDiarizer.hopSamples, "\(total)")
                }
            }
        }
    }

    func testEmbeddingMaskFramesLineUpInTimeWithSegmentationFrames() {
        let frames = CoreMLSpeakerDiarizer.framesPerWindow
        let frameSeconds = 10.0 / Double(frames)
        let total = 23 * second + second / 2
        let last = CoreMLSpeakerDiarizer.analysisWindows(totalSamples: total).last!
        let realFrames = Int(ceil(Double(last.length) / Double(window) * Double(frames)))
        var mapped: [Int] = []
        for e in 0..<frames {
            guard let t = CoreMLSpeakerDiarizer.segmentationFrame(forEmbeddingFrame: e, in: last) else { continue }
            mapped.append(t)
            let embeddingCentre = Double(last.embeddingStart) / Double(second) + (Double(e) + 0.5) * frameSeconds
            let segmentationStart = Double(last.start) / Double(second) + Double(t) * frameSeconds
            XCTAssertGreaterThanOrEqual(embeddingCentre, segmentationStart - 1e-9)
            XCTAssertLessThan(embeddingCentre, segmentationStart + frameSeconds)
        }
        // The first 1.5 s of the embedding's audio are context, then every
        // real segmentation frame appears once, in order.
        XCTAssertEqual(mapped, Array(0..<realFrames))
        XCTAssertNil(CoreMLSpeakerDiarizer.segmentationFrame(forEmbeddingFrame: 0, in: last))

        // A regular window maps frame for frame.
        let regular = CoreMLSpeakerDiarizer.AnalysisWindow(start: 5 * second, length: window, embeddingStart: 5 * second)
        XCTAssertEqual((0..<frames).map { CoreMLSpeakerDiarizer.segmentationFrame(forEmbeddingFrame: $0, in: regular) }, Array(0..<frames))
    }

    // MARK: - With the installed speaker models

    /// One synthetic voice, cut at lengths where the last 10 s window holds
    /// about 6 s of speech and 4 s of silence. When the voice embedding heard
    /// that silence, it read as a second person at the very end of the clip.
    func testOneVoiceWithUnevenLengthStaysOneSpeakerToTheEnd() async throws {
        guard let modelDir = Self.speakerModelDirectory() else {
            throw XCTSkip("no speaker models under WAI_MODELS_ROOT")
        }
        let diarizer = CoreMLSpeakerDiarizer()
        let cases: [(voice: String, text: String, seconds: [Double])] = [
            ("Daniel", Self.englishText, [11.2, 16.3]),
            ("Milena", Self.russianText, [11.2, 16.3]),
        ]
        for (voice, text, cuts) in cases {
            let speech = try Self.synthesize(text, voice: voice)
            for seconds in cuts {
                let count = Int(seconds * Double(CoreMLSpeakerDiarizer.sampleRate))
                XCTAssertGreaterThanOrEqual(speech.count, count, "\(voice) speech is shorter than the cut")
                let clip = Array(speech.prefix(count))
                let result = try await diarizer.diarize(samples: clip, modelDirectory: modelDir)
                let label = "\(voice) \(seconds) s"

                XCTAssertEqual(
                    Set(result.segments.map(\.speakerID)),
                    ["Speaker 1"],
                    "\(label): \(Self.describe(result.segments))"
                )
                let last = try XCTUnwrap(result.segments.last, label)
                XCTAssertLessThanOrEqual(last.end, seconds + 1e-6, "\(label): a turn runs past the clip")
                XCTAssertGreaterThan(last.end, seconds - 1.0, "\(label): the last second lost its speaker")
            }
        }
    }

    // MARK: - Helpers

    private static let englishText = """
    I want to write down a few thoughts about the plan for this week before I forget them. \
    First, the new build should go out on Monday morning, after the tests finish and the \
    release notes are ready. Second, we need to look again at the way the recorder handles \
    long meetings, because the last one stopped transcribing after about forty minutes.
    """

    private static let russianText = """
    Хочу записать несколько мыслей о планах на эту неделю, пока я их не забыл. Во-первых, \
    новая сборка должна выйти в понедельник утром, после того как закончатся тесты и будут \
    готовы заметки к выпуску. Во-вторых, нужно ещё раз посмотреть, как программа записывает \
    длинные встречи, потому что последняя перестала распознаваться примерно через сорок минут.
    """

    private static func describe(_ segments: [DiarizationSegment]) -> String {
        segments
            .map { String(format: "%@ %.2f-%.2f", $0.speakerID, $0.start, $0.end) }
            .joined(separator: ", ")
    }

    /// Speaks `text` with a macOS system voice into a temporary file and
    /// returns 16 kHz mono samples. `say -o` writes the file and plays nothing.
    private static func synthesize(_ text: String, voice: String) throws -> [Float] {
        let say = "/usr/bin/say"
        guard FileManager.default.isExecutableFile(atPath: say) else {
            throw XCTSkip("macOS speech synthesis is not available")
        }
        let voices = try run(say, ["-v", "?"])
        guard voices.split(separator: "\n").contains(where: { $0.split(separator: " ").first == Substring(voice) }) else {
            throw XCTSkip("System voice \(voice) is not installed")
        }
        let dir = URL.temporaryDirectory.appending(path: "diarizer-say-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appending(path: "text.txt", directoryHint: .notDirectory)
        let aiff = dir.appending(path: "speech.aiff", directoryHint: .notDirectory)
        try Data(text.utf8).write(to: source)
        _ = try run(say, ["-v", voice, "-f", source.path, "-o", aiff.path])
        return try AudioFileReader().samples(from: aiff)
    }

    private static func run(_ tool: String, _ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw XCTSkip("\(tool) exited with \(process.terminationStatus)")
        }
        return String(decoding: data, as: UTF8.self)
    }

    /// Only in the folder of models that the run names, as in the end-to-end
    /// tests. What the installed Ramble uses is never opened.
    private static func speakerModelDirectory() -> URL? {
        guard let root = ProcessInfo.processInfo.environment["WAI_MODELS_ROOT"], !root.isEmpty else { return nil }
        let base = URL(fileURLWithPath: root, isDirectory: true)
            .appending(path: "speaker-diarization-coreml", directoryHint: .isDirectory)
        guard let enumerator = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil) else {
            return nil
        }
        for case let url as URL in enumerator where url.lastPathComponent == "wespeaker_v2.mlmodelc"
            && FileManager.default.fileExists(atPath: url.deletingLastPathComponent()
                .appending(path: "pyannote_segmentation.mlmodelc").path) {
            return url.deletingLastPathComponent()
        }
        return nil
    }
}
