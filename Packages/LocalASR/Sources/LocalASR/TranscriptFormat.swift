import Darwin
import DictationCore
import Foundation

public enum TranscriptFormat: String, Sendable, CaseIterable {
    case txt, json, srt, vtt

    public func render(
        _ transcript: FileTranscript,
        diarization: DiarizationResult? = nil,
        speakerNames: [String: String] = [:]
    ) throws -> Data {
        func speaker(for start: Double, end: Double) -> String? {
            guard let segments = diarization?.segments, !segments.isEmpty else { return nil }
            guard let id = SpeakerClustering.speaker(for: start..<max(start, end), in: segments) else { return nil }
            return speakerNames[id] ?? id
        }

        switch self {
        case .txt:
            guard let diarization, !diarization.segments.isEmpty, !transcript.words.isEmpty else {
                return Data((transcript.text + "\n").utf8)
            }
            var lines: [String] = []
            var currentSpeaker: String?
            var currentWords: [String] = []
            for word in transcript.words {
                let label = speaker(for: word.start, end: word.end) ?? currentSpeaker ?? "Speaker 1"
                if let prev = currentSpeaker, prev != label, !currentWords.isEmpty {
                    lines.append("\(prev): \(currentWords.joined(separator: " "))")
                    currentWords = []
                }
                currentSpeaker = label
                currentWords.append(word.text)
            }
            if let prev = currentSpeaker, !currentWords.isEmpty {
                lines.append("\(prev): \(currentWords.joined(separator: " "))")
            }
            return Data((lines.joined(separator: "\n") + "\n").utf8)

        case .json:
            let words: [[String: Any]] = transcript.words.map { word in
                var row: [String: Any] = ["text": word.text, "start": word.start, "end": word.end]
                if let confidence = word.confidence { row["confidence"] = confidence }
                if let label = speaker(for: word.start, end: word.end) { row["speaker"] = label }
                return row
            }
            var payload: [String: Any] = [
                "schemaVersion": 1, "text": transcript.text, "duration": transcript.duration, "words": words,
            ]
            if let diarization, !diarization.segments.isEmpty {
                payload["segments"] = diarization.segments.map { seg in
                    [
                        "start": seg.start,
                        "end": seg.end,
                        "speaker": speakerNames[seg.speakerID] ?? seg.speakerID,
                    ] as [String: Any]
                }
            }
            var data = try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            data.append(0x0a)
            return data

        case .srt, .vtt:
            var groups: [[ASRResult.Word]] = []
            var current: [ASRResult.Word] = []
            var characters = 0
            for word in transcript.words {
                let speakerChanged: Bool
                if let first = current.first {
                    speakerChanged = speaker(for: first.start, end: first.end) != speaker(for: word.start, end: word.end)
                } else {
                    speakerChanged = false
                }
                if let first = current.first, let last = current.last,
                   speakerChanged
                    || characters + word.text.count + 1 > 84
                    || word.end - first.start > 6
                    || word.start - last.end > 0.8 {
                    groups.append(current)
                    current = []
                    characters = 0
                }
                current.append(word)
                characters += word.text.count + 1
            }
            if !current.isEmpty { groups.append(current) }
            var output = self == .vtt ? "WEBVTT\n\n" : ""
            for (index, group) in groups.enumerated() {
                guard let first = group.first, let last = group.last, transcript.duration >= 0.001 else { continue }
                let start = min(first.start, max(0, transcript.duration - 0.001))
                let next = index + 1 < groups.count ? groups[index + 1][0].start : transcript.duration
                let end = min(transcript.duration, max(start + 0.001, min(next, max(last.end, last.start + 0.08))))
                if self == .srt { output += "\(index + 1)\n" }
                output += "\(stamp(start)) --> \(stamp(end))\n"
                let label = speaker(for: first.start, end: last.end)
                var lines: [String] = []
                var line = label.map { "\($0): " } ?? ""
                for word in group {
                    if !line.isEmpty, line.count + word.text.count + 1 > 42 {
                        lines.append(line)
                        line = ""
                    }
                    if !line.isEmpty, !line.hasSuffix(" ") { line += " " }
                    line += word.text
                }
                if !line.isEmpty { lines.append(line) }
                output += lines.joined(separator: "\n") + "\n\n"
            }
            return Data(output.utf8)
        }
    }

    private func stamp(_ seconds: Double) -> String {
        let milliseconds = max(0, Int((seconds * 1000).rounded(.down)))
        return String(format: "%02d:%02d:%02d%@%03d", milliseconds / 3_600_000,
                      milliseconds / 60_000 % 60, milliseconds / 1000 % 60,
                      self == .srt ? "," : ".", milliseconds % 1000)
    }

    /// Publish only a completed transcript. RENAME_EXCL atomically refuses an
    /// existing destination, including one created after the CLI's preflight.
    public func write(
        _ transcript: FileTranscript,
        to destination: URL,
        diarization: DiarizationResult? = nil,
        speakerNames: [String: String] = [:]
    ) throws {
        let data = try render(transcript, diarization: diarization, speakerNames: speakerNames)
        let temporary = destination.deletingLastPathComponent().appending(path: ".openramble-\(UUID()).tmp")
        let descriptor = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer {
            try? handle.close()
            try? FileManager.default.removeItem(at: temporary)
        }
        try handle.write(contentsOf: data)
        try handle.close()
        guard renamex_np(temporary.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
    }
}
