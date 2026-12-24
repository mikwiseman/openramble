import Foundation

/// A transcript as text — for the clipboard, a file, or another app.
///
/// Speaker names come from the channel at render time, so relabelling is a
/// metadata edit rather than a rewrite. Timestamps are always included: a
/// checkbox for them is exactly the kind of option this app refuses, and
/// removing them is a find-and-replace in any editor. Pure.
public enum MeetingTranscriptFormatter {
    public static var defaultNames: [MeetingChannel: String] { [.microphone: L10n.tr("You"), .system: L10n.tr("Others")] }
    public static var failedLine: String { L10n.tr("[couldn't transcribe this part]") }

    /// - Parameter speakers: `false` for an imported file. Its one stream
    ///   of sound is on the microphone's channel, and it is not "You": who
    ///   speaks in a file is not something the app knows.
    public static func plainText(
        _ utterances: [MeetingUtterance],
        names: [MeetingChannel: String] = defaultNames,
        speakers: Bool = true,
        speakerNames: [String: String] = [:]
    ) -> String {
        ordered(utterances).map { utterance in
            let heading = speakers || utterance.speakerID != nil
                ? "\(speakerDisplayName(for: utterance, channelNames: names, speakerNames: speakerNames)) · \(timestamp(utterance.start))"
                : timestamp(utterance.start)
            return "\(heading)\n\(body(utterance))"
        }.joined(separator: "\n\n")
    }

    /// - Parameters:
    ///   - note: a line that survives in the artefact — "only the microphone
    ///     was recorded" — when the recording was one-sided.
    public static func markdown(
        _ utterances: [MeetingUtterance],
        title: String,
        subtitle: String,
        note: String? = nil,
        names: [MeetingChannel: String] = defaultNames,
        speakers: Bool = true,
        speakerNames: [String: String] = [:]
    ) -> String {
        var lines = ["# \(title)", "", subtitle, "", L10n.tr("> Recorded with Ramble. This transcript was produced on this Mac.")]
        if let note { lines += ["", "> \(note)"] }
        for utterance in ordered(utterances) {
            let heading = speakers || utterance.speakerID != nil
                ? "**\(speakerDisplayName(for: utterance, channelNames: names, speakerNames: speakerNames))** · \(timestamp(utterance.start))"
                : "**\(timestamp(utterance.start))**"
            lines += ["", heading, body(utterance)]
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Structured Markdown tailored for AI coding and writing agents.
    /// Includes recording metadata, optional on-device summary, and speaker-labeled transcript.
    ///
    /// - Parameter pictures: what the screen showed, by the ID of the utterance
    ///   it belongs to. An agent on this computer opens them by their path.
    public static func agentMarkdown(
        metadata: MeetingRecordingMetadata,
        utterances: [MeetingUtterance],
        pictures: [MeetingUtterance.ID: [RecordingPictures.Picture]] = [:],
        picturesOnTheirWayTo folder: String? = nil,
        names: [MeetingChannel: String] = defaultNames
    ) -> String {
        let formatter = ISO8601DateFormatter()
        let dateString = formatter.string(from: metadata.startedAt)
        let heading = (metadata.title?.trimmingCharacters(in: .whitespacesAndNewlines))
            .flatMap { $0.isEmpty ? nil : $0 } ?? "Recording \(dateString)"
        let kind: String
        if metadata.captureKind == .screen {
            kind = "Screen recording"
        } else if metadata.isImported {
            kind = "Imported audio"
        } else if metadata.isMeeting {
            kind = "Meeting"
        } else {
            kind = "Voice note"
        }

        let orderedUtterances = ordered(utterances)
        let speakersEnabled = !metadata.isImported
        var uniqueSpeakers: [String] = []
        var seenSpeakers: Set<String> = []
        for utterance in orderedUtterances where speakersEnabled || utterance.speakerID != nil {
            let label = speakerDisplayName(
                for: utterance,
                channelNames: names,
                speakerNames: metadata.speakerNames
            )
            if seenSpeakers.insert(label).inserted {
                uniqueSpeakers.append(label)
            }
        }

        var lines: [String] = [
            "# \(heading)",
            "",
            "- **ID:** `\(metadata.id.uuidString)`",
            "- **Date:** \(dateString)",
            "- **Duration:** \(timestamp(metadata.duration))",
            "- **Type:** \(kind)",
        ]
        if !uniqueSpeakers.isEmpty {
            lines.append("- **Speakers:** \(uniqueSpeakers.joined(separator: ", "))")
        }

        if let summary = metadata.summary {
            let summaryMarkdown = summary.markdown
            if !summaryMarkdown.isEmpty {
                lines += ["", summaryMarkdown]
            }
        }

        lines += ["", "## Transcript"]
        if !pictures.isEmpty {
            lines += ["", "The pictures are files on this computer and show the screen while this was said. Look at them: \"this\" and \"here\" are on them, often where the pointer is."]
        } else if let folder {
            lines += ["", "Pictures of the screen are being saved in <\(folder)>, named by the minute, second and hundredth they show. Look at them: \"this\" and \"here\" are on them, often where the pointer is."]
        }
        if orderedUtterances.isEmpty {
            lines += ["", "_No transcript available._"]
        } else {
            for utterance in orderedUtterances {
                let lineHeading = speakersEnabled || utterance.speakerID != nil
                    ? "**\(speakerDisplayName(for: utterance, channelNames: names, speakerNames: metadata.speakerNames))** · \(timestamp(utterance.start))"
                    : "**\(timestamp(utterance.start))**"
                lines += ["", lineHeading, body(utterance)]
                // The path in <> may hold spaces, as "Application Support" does.
                lines += (pictures[utterance.id] ?? []).map { "![Screen at \(timestamp($0.time))](<\($0.path)>)" }
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    public static func speakerDisplayName(
        for utterance: MeetingUtterance,
        channelNames: [MeetingChannel: String] = defaultNames,
        speakerNames: [String: String] = [:]
    ) -> String {
        if let speakerID = utterance.speakerID {
            return speakerNames[speakerID] ?? speakerLabel(speakerID)
        }
        return name(utterance.channel, channelNames)
    }

    /// "Speaker 2" in the person's language. The clustering calls its voices
    /// "Speaker 1", "Speaker 2"; anything else is a name and stays as it is.
    public static func speakerLabel(_ id: String) -> String {
        guard id.hasPrefix("Speaker "), let number = Int(id.dropFirst("Speaker ".count)) else { return id }
        return L10n.tr("Speaker %@", String(number))
    }

    /// `hh:mm:ss`, always three fields, so a column of them lines up.
    public static func timestamp(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        return String(format: "%02d:%02d:%02d", total / 3_600, (total % 3_600) / 60, total % 60)
    }

    private static func ordered(_ utterances: [MeetingUtterance]) -> [MeetingUtterance] {
        utterances.sorted { $0.start < $1.start }
    }

    private static func name(_ channel: MeetingChannel, _ names: [MeetingChannel: String]) -> String {
        names[channel] ?? defaultNames[channel] ?? channel.rawValue
    }

    private static func body(_ utterance: MeetingUtterance) -> String {
        utterance.isFailed ? failedLine : utterance.text
    }
}
