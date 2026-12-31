// The pieces of a recording that the Mac reads while it is being made, for the
// microphone alone: live BLOCK RECORDING.wav > PIECES, BLOCK in frames of 16 kHz.
//
//   swiftc -O -o live main.swift MeetingSegmentPolicy.swift SpeechSegmenter.swift
//       QuietVoice.swift MeetingRecording.swift LoudnessEnvelope.swift
//
// (this file as main.swift, the others from Packages/DictationCore/Sources/DictationCore)
import Foundation

enum L10n { static func tr(_ text: String, _ rest: String...) -> String { text } }

let arguments = CommandLine.arguments, size = Int(arguments[1])!
let sound: [Float] = try Data(contentsOf: URL(fileURLWithPath: arguments[2])).dropFirst(44)
    .withUnsafeBytes { $0.bindMemory(to: Int16.self).map { Float($0) / 32_768 } }
var policy = MeetingSegmentPolicy(channel: .microphone, parameters: .capture(channel: .microphone))
var pieces: [MeetingSegmentRef] = []
for start in stride(from: 0, to: sound.count, by: size) {
    let block = sound[start..<min(sound.count, start + size)]
    let peak = block.reduce(0) { max($0, abs($1)) }
    if let piece = policy.observe(peak: peak, count: block.count) { pieces.append(piece) }
}
if let last = policy.flush() { pieces.append(last) }
for piece in pieces { print(piece.startFrame, piece.endFrame) }
