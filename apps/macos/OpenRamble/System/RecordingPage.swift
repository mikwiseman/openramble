import DictationAudio
import DictationCore
import Foundation
import RambleCore

/// A recording as one page that a person can send to someone else: a single
/// file with the words and the sound in it, which opens in any browser, also
/// without the internet.
///
/// Every Ramble draws the same page (`core/ramble-page`). Here is what this Mac
/// puts on it, and how it gets to the disk. The app and the command line both
/// make it with `make`.
struct RecordingPage: Encodable, Equatable, Sendable {
    struct Line: Encodable, Equatable, Sendable {
        /// Empty where only one person speaks.
        var speaker: String
        var start: TimeInterval
        /// Empty where the sound could not be turned into words.
        var text: String
    }

    /// The page's own words, for whoever opens it.
    struct Words: Encodable, Equatable, Sendable {
        var play = L10n.tr("Play")
        var pause = L10n.tr("Pause")
        var copy = L10n.tr("Copy")
        var copied = L10n.tr("Copied")
        var missing = L10n.tr("Not recognized")
        var unfinished: String?
        var field = L10n.tr("The recording, moment by moment")
        var made = L10n.tr("Made with Ramble, without the internet.")
    }

    enum Failure: LocalizedError, Equatable {
        case noWords
        case notDrawn

        var errorDescription: String? {
            switch self {
            case .noWords: L10n.tr("This recording has no words yet.")
            case .notDrawn: L10n.tr("The page could not be drawn.")
            }
        }
    }

    /// Where the page goes.
    enum Place: Sendable {
        /// Under the recording's name, beside whatever has that name already.
        case folder(URL)
        /// Exactly there, in place of what was there.
        case file(URL)
    }

    var language = L10n.shared.language.rawValue
    var title: String
    var when: String
    var seconds: TimeInterval
    var lines: [Line]
    /// How loud each moment was. Numbers, because that is what the page reads.
    var loudness: [UInt8]
    var notes: String?
    var sound: String?
    var words = Words()

    init(
        _ recording: MeetingRecordingMetadata,
        utterances: [MeetingUtterance],
        peaks: Data? = nil,
        notes: String? = nil,
        hasSound: Bool = false
    ) {
        title = RecordingTime.title(of: recording)
        when = RecordingTime.line(for: recording)
        seconds = recording.duration
        lines = utterances
            .filter { $0.isFailed || !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .sorted { $0.start < $1.start }
            .map { said in
                Line(
                    speaker: Self.speaker(of: said, in: recording),
                    start: said.start,
                    text: said.isFailed ? "" : said.text.trimmingCharacters(in: .whitespacesAndNewlines)
                )
            }
        // One voice in the whole recording needs no name beside every paragraph.
        if Set(lines.map(\.speaker)).count < 2 {
            for index in lines.indices { lines[index].speaker = "" }
        }
        loudness = peaks.map { Array(recordingLoudness(peaks: $0)) } ?? []
        self.notes = notes ?? recording.summary?.markdown
        sound = hasSound ? "audio/mp4" : nil
        if recording.transcriptionState == .partial { words.unfinished = L10n.tr("Partial transcript") }
    }

    /// The names the recording shows, but for "You": whoever opens the page is
    /// somebody else.
    private static func speaker(of said: MeetingUtterance, in recording: MeetingRecordingMetadata) -> String {
        if recording.isImported, said.speakerID == nil { return "" }
        return MeetingTranscriptFormatter.speakerDisplayName(
            for: said,
            channelNames: [.microphone: L10n.tr("Me"), .system: L10n.tr("Others")],
            speakerNames: recording.speakerNames
        )
    }

    // MARK: - Making it

    /// Makes the page of a recording and returns where it is. Blocking, and
    /// meant to be called off the main actor: an hour of sound is encoded here.
    static func make(
        _ recording: MeetingRecordingMetadata,
        from store: MeetingStore,
        notes: String? = nil,
        withSound: Bool = true,
        at place: Place
    ) throws -> URL {
        let utterances = store.transcript(for: recording.id)?.utterances ?? []
        let sound = withSound ? try soundToSend(of: recording.id, from: store) : nil
        defer { if let sound { try? FileManager.default.removeItem(at: sound) } }
        let page = RecordingPage(
            recording,
            utterances: utterances,
            peaks: store.peaksURL(for: recording.id).flatMap { FileManager.default.contents(atPath: $0.path) },
            notes: notes,
            hasSound: sound != nil
        )
        guard !page.lines.isEmpty else { throw Failure.noWords }
        return try page.write(sound: sound, to: place)
    }

    /// The sound small enough to send, about 15 MB an hour, with both sides in
    /// both ears. A file of its own for the moment; `nil` when the recording
    /// has lost its sound, because the words are worth a page without it.
    private static func soundToSend(of id: UUID, from store: MeetingStore) throws -> URL? {
        guard let source = store.audioURL(for: id) else { return nil }
        let small = FileManager.default.temporaryDirectory
            .appending(path: "ramble-page-\(UUID().uuidString).m4a", directoryHint: .notDirectory)
        do {
            try MeetingAudioExporter.export(from: source, to: small)
        } catch let failure as MeetingAudioExporter.Failure {
            // The WAV becomes an archive once the words are written. Look
            // again when that happened just now.
            guard case .unreadable = failure, let archive = store.audioURL(for: id), archive != source else { throw failure }
            try MeetingAudioExporter.export(from: archive, to: small)
        }
        return small
    }

    // MARK: - Writing it

    func write(sound: URL?, to place: Place) throws -> URL {
        guard let json = String(data: try JSONEncoder().encode(self), encoding: .utf8),
              let page = recordingPage(recording: json) else { throw Failure.notDrawn }
        switch place {
        case .file(let url):
            // The old file stays until the new one is whole.
            let whole = url.deletingLastPathComponent()
                .appending(path: ".\(UUID().uuidString).html", directoryHint: .notDirectory)
            guard try Self.write(page, sound: sound, to: whole) else { throw POSIXError(.EEXIST) }
            guard rename(whole.path, url.path) == 0 else {
                let failure = Self.lastFailure
                try? FileManager.default.removeItem(at: whole)
                throw failure
            }
            return url
        case .folder(let folder):
            let name = pageFileName(title: title)
            let plain = (name as NSString).deletingPathExtension
            for number in 1..<1_000 {
                let url = folder.appending(path: number == 1 ? name : "\(plain) \(number).html", directoryHint: .notDirectory)
                if try Self.write(page, sound: sound, to: url) { return url }
            }
            throw POSIXError(.EEXIST)
        }
    }

    /// The page around its sound, piece by piece, so an hour of it is never in
    /// memory at once. `false` when a file with that name is there already.
    private static func write(_ page: FfiPage, sound: URL?, to url: URL) throws -> Bool {
        let descriptor = open(url.path, O_WRONLY | O_CREAT | O_EXCL, 0o644)
        guard descriptor >= 0 else {
            if errno == EEXIST { return false }
            throw lastFailure
        }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        do {
            try file.write(contentsOf: Data(page.before.utf8))
            if let sound {
                let reader = try FileHandle(forReadingFrom: sound)
                defer { try? reader.close() }
                // Base64 turns three bytes into four letters: pieces of a
                // multiple of three join without a seam.
                while let piece = try reader.read(upToCount: 3 * 256 * 1_024), !piece.isEmpty {
                    try file.write(contentsOf: piece.base64EncodedData())
                }
            }
            try file.write(contentsOf: Data(page.after.utf8))
            try file.close()
        } catch {
            // Half a page is not a page.
            try? file.close()
            try? FileManager.default.removeItem(at: url)
            throw error
        }
        return true
    }

    private static var lastFailure: POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
}
