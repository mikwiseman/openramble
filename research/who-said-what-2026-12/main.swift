// The app's own code over a recorded meeting:
//   say cut MEETING.wav                       prints the pieces in which the app reads it, for read.c
//   say READING.jsonl MEETING.turns OUT.json [WORDS-READ-AGAIN.jsonl | none]
//   say again READING.jsonl MEETING.turns     prints what the app would read once more
//
// Built from the sources of DictationCore that it needs:
//   cd Packages/DictationCore/Sources/DictationCore
//   swiftc -O -swift-version 6 -o say <here>/main.swift SpeakerClustering.swift SpeakerParting.swift WordClock.swift \
//     WordFix.swift LittleWords.swift MeetingRecording.swift MeetingSegmentPolicy.swift SpeechSegmenter.swift LoudnessEnvelope.swift \
//     MeetingUtteranceAssembler.swift VoiceprintStore.swift LocalFile.swift
// A reading is what read.c writes: a line for each piece, with its frames, its text and its words with their times.
import Foundation

enum L10n { static func tr(_ text: String, _ rest: String...) -> String { text } }

struct Piece: Decodable {
    struct Word: Decodable {
        let text: String, start: Double, end: Double
        init(from decoder: Decoder) throws {
            var parts = try decoder.unkeyedContainer()
            text = try parts.decode(String.self)
            start = try parts.decode(Double.self)
            end = try parts.decode(Double.self)
        }
    }

    let a: Int, b: Int, text: String, words: [Word]
}

func reading(_ path: String) throws -> [Piece] {
    try String(contentsOfFile: path, encoding: .utf8).split(separator: "\n").map {
        try JSONDecoder().decode(Piece.self, from: Data($0.utf8))
    }
}

func turns(_ path: String) throws -> [DiarizationTurnInput] {
    let data = try Data(contentsOf: URL(fileURLWithPath: path))
    return data.withUnsafeBytes { raw in
        let numbers = raw.bindMemory(to: Float.self)
        return stride(from: 0, to: numbers.count, by: 258).map {
            DiarizationTurnInput(
                start: Double(numbers[$0]), end: Double(numbers[$0 + 1]), embedding: Array(numbers[$0 + 2 ..< $0 + 258])
            )
        }
    }
}

/// 16 kHz, one channel, 16 bits, cut as the other side of a live call is.
func cut(_ path: String) throws {
    let sound: [Int16] = try Data(contentsOf: URL(fileURLWithPath: path)).dropFirst(44).withUnsafeBytes {
        Array($0.bindMemory(to: Int16.self))
    }
    var policy = MeetingSegmentPolicy(channel: .system, parameters: .capture(channel: .system))
    var pieces: [MeetingSegmentRef] = []
    for start in stride(from: 0, to: sound.count, by: 1_600) {
        let block = sound[start ..< min(sound.count, start + 1_600)]
        let peak = block.map { abs(Float($0) / 32_768) }.max() ?? 0
        if let piece = policy.observe(peak: peak, count: block.count) { pieces.append(piece) }
    }
    if let piece = policy.flush() { pieces.append(piece) }
    for piece in pieces { print(piece.startFrame, piece.endFrame) }
}

var arguments = Array(CommandLine.arguments.dropFirst())
if arguments.first == "cut" {
    try cut(arguments[1])
    exit(0)
}
let showsAgain = arguments.first == "again"
if showsAgain { arguments.removeFirst() }

let pieces = try reading(arguments[0])
var assembler = MeetingUtteranceAssembler()
var said: [MeetingUtterance] = []
for piece in pieces {
    said += assembler.append(.init(
        channel: .system, start: Double(piece.a) / 16_000, end: Double(piece.b) / 16_000, text: piece.text
    ))
}
said += assembler.flush()
let voices = SpeakerClustering.cluster(turns: try turns(arguments[1]))

if showsAgain {
    for one in said where Set(voices.segments.filter { $0.end > one.start && $0.start < one.end }.map(\.speakerID)).count > 1 {
        for start in stride(from: one.start, to: one.end, by: 30) {
            print(Int(start * 16_000), Int(min(one.end, start + 30) * 16_000))
        }
    }
} else {
    var heard: [UUID: [WordTimestamp]] = [:]
    if arguments.count < 4 || arguments[3] != "none" {
        let words = arguments.count < 4 ? pieces.flatMap(\.words) : try reading(arguments[3]).flatMap(\.words)
        for one in said {
            heard[one.id] = words.filter { $0.start >= one.start - 0.01 && $0.start < one.end }
                .map { WordTimestamp(text: $0.text, start: $0.start - one.start, end: $0.end - one.start) }
        }
    }
    struct Line: Encodable { let speaker: String?, text: String }
    struct Done: Encodable { let voices: Int, paragraphs: Int, lines: [Line] }
    let lines = SpeakerClustering.assignSpeakers(to: said, segments: voices.segments, heard: heard)
    try JSONEncoder().encode(Done(
        voices: voices.centroids.count, paragraphs: said.count, lines: lines.map { Line(speaker: $0.speakerID, text: $0.text) }
    )).write(to: URL(fileURLWithPath: arguments[2]))
}
