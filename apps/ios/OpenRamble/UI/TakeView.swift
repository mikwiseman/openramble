import AVFoundation
import DictationCore
import LocalASR
import OpenRambleKit
import SwiftUI

/// One take on its own page: editorial serif words to read, send on, and refine;
/// paired with the recording behind them to hear what was said.
///
/// The words and the sound are one thing here. Play the take and each word
/// turns to full ink as it is spoken; tap any word and the take plays from it.
/// So a word the model misheard is one tap from the truth.
struct TakeView: View {
    let id: Take.ID
    @Environment(TakeStore.self) private var store
    @Environment(Dictation.self) private var dictation
    @Environment(DiarizationSetup.self) private var diarization
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var loaded = false
    @State private var editing = false
    @State private var player = AudioPlayer()
    @State private var lines: [Reading.Line] = []
    @State private var timeline: WordTimeline?
    @State private var confirmsDelete = false
    @State private var confirmsWritingAgain = false
    @State private var copied = false
    @State private var workingIntelligence = false
    @State private var previousBeforeRewrite: String?
    @State private var activeSummary: MeetingSummary?
    @State private var intelligenceError: String?
    @FocusState private var editorFocused: Bool

    var body: some View {
        if let take = store.take(id) {
            page(take)
        } else {
            ContentUnavailableView("Deleted", systemImage: "trash")
        }
    }

    private func page(_ take: Take) -> some View {
        content(take)
            .background(Color(.systemBackground))
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                guard !loaded else { return }
                text = take.text
                loaded = true
                align()
            }
            .onChange(of: take.text) { _, written in
                // The words arrived, or were written again, while this page was open.
                guard !editing else { return }
                text = written
                align()
            }
            .task(id: text) {
                // Edits are kept a moment after typing stops.
                guard loaded, editing, text != take.text, take.state == .written else { return }
                try? await Task.sleep(for: .milliseconds(600))
                guard !Task.isCancelled else { return }
                save()
            }
            .onDisappear {
                player.stop()
                save()
            }
            .toolbar { toolbar(take) }
            .toolbar(editing ? .hidden : .visible, for: .bottomBar)
            .overlay(alignment: .bottom) {
                NoticeView().padding(.bottom, 12)
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                if previousBeforeRewrite != nil || workingIntelligence || intelligenceError != nil {
                    VStack(spacing: 8) {
                        if workingIntelligence {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text("Working on this iPhone…")
                                    .font(.footnote.weight(.medium))
                                    .foregroundStyle(.secondary)
                                Spacer()
                            }
                            .padding(.horizontal, Theme.margin)
                            .padding(.vertical, 10)
                            .background(.ultraThinMaterial)
                        } else if let original = previousBeforeRewrite {
                            HStack(spacing: 10) {
                                Image(systemName: "sparkles")
                                    .foregroundStyle(.tint)
                                Text("Rewritten on this iPhone.")
                                    .font(.footnote.weight(.medium))
                                Spacer()
                                Button("Restore") {
                                    text = original
                                    previousBeforeRewrite = nil
                                    save()
                                    align()
                                }
                                .font(.footnote.weight(.semibold))
                                Button {
                                    previousBeforeRewrite = nil
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, Theme.margin)
                            .padding(.vertical, 10)
                            .background(.ultraThinMaterial)
                        } else if let err = intelligenceError {
                            HStack(spacing: 10) {
                                Text(err)
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Button("Dismiss") { intelligenceError = nil }
                                    .font(.footnote.weight(.semibold))
                            }
                            .padding(.horizontal, Theme.margin)
                            .padding(.vertical, 10)
                            .background(.ultraThinMaterial)
                        }
                    }
                }
            }
            .sheet(item: Binding(
                get: { activeSummary.map { SummarySheetItem(summary: $0) } },
                set: { if $0 == nil { activeSummary = nil } }
            )) { item in
                TakeSummarySheet(summary: item.summary)
            }
            .userActivity(KeyboardBridge.handoffActivityType, isActive: take.hasWords) { activity in
                activity.title = "OpenRamble Take"
                activity.isEligibleForHandoff = true
                activity.userInfo = ["text": text]
            }
    }

    @ToolbarContentBuilder private func toolbar(_ take: Take) -> some ToolbarContent {
        ToolbarItem(placement: .principal) {
            VStack(spacing: 1) {
                Text(take.recordedAt.formatted(.dateTime.weekday(.wide).hour().minute()))
                    .font(.subheadline.weight(.medium))
                Text(details(take))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
        }
        if take.state == .written {
            ToolbarItem(placement: .topBarTrailing) {
                if editing {
                    Button("Done", systemImage: "checkmark") { endEditing() }
                } else {
                    Button("Edit", systemImage: "pencil") { beginEditing() }
                }
            }
        }
        if let audio = store.audioURL(for: take) {
            ToolbarItem(placement: .bottomBar) {
                Button {
                    player.toggle(audio)
                } label: {
                    Label(
                        player.isPlaying ? "Pause" : "Play",
                        systemImage: player.isPlaying ? "pause.fill" : "play.fill"
                    )
                    .contentTransition(.symbolEffect(.replace))
                }
            }
        }
        ToolbarSpacer(.flexible, placement: .bottomBar)
        ToolbarItemGroup(placement: .bottomBar) {
            if take.hasWords {
                Button {
                    var current = take
                    current.text = text
                    dictation.copy(current)
                    copied = true
                    Task {
                        try? await Task.sleep(for: .milliseconds(1200))
                        copied = false
                    }
                } label: {
                    Label(
                        copied ? "Copied" : "Copy",
                        systemImage: copied ? "checkmark" : "doc.on.doc"
                    )
                    .foregroundStyle(copied ? Theme.success : .primary)
                    .contentTransition(.symbolEffect(.replace))
                }
                ShareLink(item: text)
                if OnDeviceIntelligence.isAvailable {
                    Menu {
                        Section("Rewrite On-Device") {
                            ForEach(OnDeviceIntelligence.RewritePreset.allCases) { preset in
                                Button(preset.title, systemImage: preset.symbol) {
                                    Task { await runRewrite(preset) }
                                }
                            }
                        }
                        Divider()
                        Button("Summarize", systemImage: "text.alignleft") {
                            Task { await runSummarize() }
                        }
                    } label: {
                        Label("Transform", systemImage: "wand.and.stars")
                    }
                    .disabled(workingIntelligence)
                }
            }
            Menu("More", systemImage: "ellipsis") {
                if let audio = store.audioURL(for: take) {
                    ShareLink(item: audio, preview: SharePreview("OpenRamble · \(take.caption)")) {
                        Label("Share Audio", systemImage: "waveform")
                    }
                    if diarization.isReady, take.state == .written {
                        Button("Identify Speakers", systemImage: "person.2.wave.2") {
                            Task { await runDiarization(audio: audio) }
                        }
                        .disabled(workingIntelligence)
                    }
                }
                if store.audioURL(for: take) != nil, take.state != .writing {
                    Button("Write Again", systemImage: "arrow.clockwise") { confirmsWritingAgain = true }
                }
                Button("Delete", systemImage: "trash", role: .destructive) { confirmsDelete = true }
            }
            // Asked where the question was asked: at the button, by the thumb.
            .confirmationDialog("Delete this take?", isPresented: $confirmsDelete, titleVisibility: .visible) {
                Button("Delete Take", role: .destructive) {
                    player.stop()
                    dictation.delete(id)
                    dismiss()
                }
            } message: {
                Text("Its words and its recording are removed from this iPhone.")
            }
            .confirmationDialog("Write this take again?", isPresented: $confirmsWritingAgain, titleVisibility: .visible) {
                Button("Write Again") {
                    player.stop()
                    Task { await dictation.writeAgain(id) }
                }
            } message: {
                Text("OpenRamble listens to the recording once more. The new words replace these, with any changes you made.")
            }
        }
    }

    @ViewBuilder private func content(_ take: Take) -> some View {
        switch take.state {
        case .written:
            if editing {
                TextEditor(text: $text)
                    .focused($editorFocused)
                    .font(Theme.page)
                    .lineSpacing(Theme.leading + 1)
                    .scrollContentBackground(.hidden)
                    .padding(.horizontal, Theme.margin - 5)
                    .padding(.top, 10)
            } else {
                Reader(
                    lines: lines,
                    // Before the take is played every word is in full ink.
                    spoken: player.position.flatMap { position in timeline.map { $0.spoken(by: position) } },
                    tappable: timeline != nil && store.audioURL(for: take) != nil
                ) { word in
                    guard let timeline, let audio = store.audioURL(for: take) else { return }
                    player.play(audio, from: timeline.start(of: word))
                }
            }
        case .writing:
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    WritingLine(progress: dictation.progress[take.id])
                    if let draft = dictation.drafts[take.id], !draft.isEmpty {
                        Text(draft)
                            .font(Theme.page)
                            .lineSpacing(Theme.leading)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Theme.margin)
                .padding(.top, 16)
                .padding(.bottom, 32)
            }
        case .silent:
            status {
                Text("No words heard in this recording.")
                    .font(Theme.page.italic())
                    .foregroundStyle(.secondary)
            }
        case let .failed(reason):
            status {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Not written.")
                        .font(Theme.page.italic())
                    Text(reason)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Button("Try again") { Task { await dictation.write(take.id) } }
                        .buttonStyle(.glass)
                }
            }
        }
    }

    private func status(@ViewBuilder _ content: () -> some View) -> some View {
        content()
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(.horizontal, Theme.margin)
            .padding(.top, 18)
    }

    private func beginEditing() {
        player.stop()
        editing = true
        editorFocused = true
    }

    private func endEditing() {
        editorFocused = false
        editing = false
        save()
        align()
    }

    private func save() {
        guard loaded, var edited = store.take(id), edited.state == .written, edited.text != text else { return }
        edited.text = text
        store.update(edited)
    }

    /// Finds when each word on the page was spoken.
    private func align() {
        lines = Reading.lines(text)
        timeline = WordTimeline(shown: Reading.words(text), heard: store.times(for: id))
    }

    private func runRewrite(_ preset: OnDeviceIntelligence.RewritePreset) async {
        guard !workingIntelligence else { return }
        let source = text
        guard !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        workingIntelligence = true
        intelligenceError = nil
        defer { workingIntelligence = false }
        do {
            let revised = try await OnDeviceIntelligence().rewrite(text: source, instruction: preset.instruction)
            previousBeforeRewrite = source
            text = revised
            save()
            align()
        } catch {
            intelligenceError = error.localizedDescription
        }
    }

    private func runSummarize() async {
        guard !workingIntelligence else { return }
        let source = text
        guard !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        workingIntelligence = true
        intelligenceError = nil
        defer { workingIntelligence = false }
        do {
            activeSummary = try await OnDeviceIntelligence().summarize(transcript: source)
        } catch {
            intelligenceError = error.localizedDescription
        }
    }

    private func runDiarization(audio: URL) async {
        guard !workingIntelligence else { return }
        workingIntelligence = true
        intelligenceError = nil
        defer { workingIntelligence = false }
        do {
            let result = try await diarization.diarize(fileURL: audio)
            guard var current = store.take(id) else { return }
            current.speakerSegments = result.segments
            let timedWords = store.times(for: id)
            if !timedWords.isEmpty, !result.segments.isEmpty {
                var lines: [String] = []
                var activeSpeaker: String?
                var buffer: [String] = []
                for word in timedWords {
                    let label = SpeakerClustering.speaker(for: word.start..<max(word.start, word.end), in: result.segments)
                        ?? activeSpeaker ?? "Speaker 1"
                    if let prev = activeSpeaker, prev != label, !buffer.isEmpty {
                        lines.append("\(prev): \(buffer.joined(separator: " "))")
                        buffer = []
                    }
                    activeSpeaker = label
                    buffer.append(word.text)
                }
                if let prev = activeSpeaker, !buffer.isEmpty {
                    lines.append("\(prev): \(buffer.joined(separator: " "))")
                }
                if !lines.isEmpty {
                    previousBeforeRewrite = text
                    text = lines.joined(separator: "\n\n")
                    current.text = text
                }
            }
            store.update(current)
            align()
        } catch {
            intelligenceError = error.localizedDescription
        }
    }

    private func details(_ take: Take) -> String {
        var parts: [String] = []
        if take.duration > 0 { parts.append(Take.clock(take.duration)) }
        if take.hasWords {
            let count = take.wordCount
            parts.append(count == 1 ? "1 word" : "\(count) words")
        }
        let speakerCount = Set((take.speakerSegments ?? []).map(\.speakerID)).count
        if speakerCount > 1 {
            parts.append("\(speakerCount) speakers")
        }
        if take.source == .file { parts.append("from a file") }
        if let seconds = take.writtenIn, take.state == .written {
            parts.append("written in \(seconds.formatted(.number.precision(.fractionLength(1)))) s")
        }
        return parts.joined(separator: "  ·  ")
    }
}

/// A take's words, set to be read and to be heard.
///
/// `spoken` is how many words the playback has reached; those are in full ink
/// and the rest are lighter. Without playback every word is in full ink.
private struct Reader: View {
    let lines: [Reading.Line]
    let spoken: Int?
    let tappable: Bool
    let hear: (Int) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(lines) { line in
                        if line.words.isEmpty {
                            // The air between two paragraphs.
                            Color.clear.frame(height: 22)
                        } else {
                            ReaderLine(line: line, inked: inked(line), tappable: tappable)
                                .equatable()
                                .id(line.id)
                        }
                    }
                }
                .font(Theme.page)
                .lineSpacing(Theme.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Theme.margin)
                .padding(.top, 16)
                .padding(.bottom, 32)
            }
            .environment(\.openURL, OpenURLAction { url in
                guard let word = ReaderLine.word(in: url) else { return .systemAction }
                hear(word)
                return .handled
            })
            .onChange(of: line(holding: spoken, in: lines)) { _, current in
                // The page follows the voice.
                guard let current else { return }
                withAnimation(reduceMotion ? nil : .smooth(duration: 0.4)) {
                    proxy.scrollTo(current, anchor: .center)
                }
            }
        }
    }

    /// How many of this line's words are in full ink: all of them without
    /// playback, otherwise the ones already spoken.
    private func inked(_ line: Reading.Line) -> Int {
        guard let spoken else { return line.words.count }
        return min(max(spoken - line.first, 0), line.words.count)
    }

    private func line(holding spoken: Int?, in lines: [Reading.Line]) -> Int? {
        guard let spoken, spoken > 0 else { return nil }
        return lines.last { !$0.words.isEmpty && $0.first < spoken }?.id
    }
}

/// One line of a take. It draws again only when its own ink changes, so a
/// long take costs one line a word, not the whole page.
private struct ReaderLine: View, Equatable {
    let line: Reading.Line
    let inked: Int
    let tappable: Bool

    private static let scheme = "openramble-word"

    var body: some View {
        Text(attributed)
            .fixedSize(horizontal: false, vertical: true)
            // VoiceOver reads the line as a sentence, not as a list of links.
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(line.words.joined(separator: " "))
    }

    private var attributed: AttributedString {
        var result = AttributedString()
        for (offset, word) in line.words.enumerated() {
            var run = AttributedString(offset + 1 < line.words.count ? word + " " : word)
            run.foregroundColor = offset < inked ? .primary : .secondary
            if tappable { run.link = URL(string: "\(Self.scheme):\(line.first + offset)") }
            result.append(run)
        }
        return result
    }

    /// The number of the word a tapped link stands for.
    static func word(in url: URL) -> Int? {
        guard url.scheme == scheme else { return nil }
        return Int(url.absoluteString.dropFirst(scheme.count + 1))
    }
}

/// Plays a take's recording and says where in it the playback is.
///
/// Uses `AVAudioPlayer` first for instant seeking on common audio files and
/// falls back to `AVPlayer` over `LocalAudioAsset` for containers like `.mov`
/// that `AVAudioPlayer` refuses.
@MainActor
@Observable
final class AudioPlayer: NSObject, AVAudioPlayerDelegate {
    private(set) var isPlaying = false
    /// Seconds into the recording, while it plays or is paused part-way;
    /// `nil` before it is played and after it ends.
    private(set) var position: TimeInterval?
    @ObservationIgnored private var activeURL: URL?
    @ObservationIgnored private var audioPlayer: AVAudioPlayer?
    @ObservationIgnored private var mediaPlayer: AVPlayer?
    @ObservationIgnored private var mediaDuration: TimeInterval?
    @ObservationIgnored private var endObserver: (any NSObjectProtocol)?
    @ObservationIgnored private var following: Task<Void, Never>?

    func toggle(_ url: URL) {
        if isPlaying {
            pause()
        } else {
            play(url, from: position ?? 0)
        }
    }

    func play(_ url: URL, from start: TimeInterval) {
        if activeURL != url {
            stop()
        }
        if audioPlayer == nil && mediaPlayer == nil {
            Task.detached(priority: .userInitiated) {
                try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
                try? AVAudioSession.sharedInstance().setActive(true)
            }
            if let made = try? AVAudioPlayer(contentsOf: url) {
                made.delegate = self
                audioPlayer = made
                activeURL = url
            } else if let asset = try? LocalAudioAsset.make(url: url) {
                let item = AVPlayerItem(asset: asset)
                let made = AVPlayer(playerItem: item)
                mediaPlayer = made
                activeURL = url
                endObserver = NotificationCenter.default.addObserver(
                    forName: .AVPlayerItemDidPlayToEndTime,
                    object: item,
                    queue: .main
                ) { [weak self] _ in
                    Task { @MainActor [weak self] in self?.stop() }
                }
                Task { [weak self] in
                    if let loaded = try? await asset.load(.duration) {
                        let seconds = loaded.seconds
                        if seconds.isFinite && seconds > 0 {
                            self?.mediaDuration = seconds
                        }
                    }
                }
            } else {
                return
            }
        }
        if let audioPlayer {
            audioPlayer.currentTime = min(max(start, 0), max(audioPlayer.duration - 0.05, 0))
            audioPlayer.play()
            isPlaying = true
            position = audioPlayer.currentTime
            follow()
            return
        }
        if let mediaPlayer {
            let duration = mediaDuration ?? mediaPlayer.currentItem?.duration.seconds
            let clamped: TimeInterval
            if let duration, duration.isFinite, duration > 0 {
                clamped = min(max(start, 0), max(duration - 0.05, 0))
            } else {
                clamped = max(start, 0)
            }
            let target = CMTime(seconds: clamped, preferredTimescale: 600)
            mediaPlayer.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
            mediaPlayer.play()
            isPlaying = true
            position = clamped
            follow()
        }
    }

    func pause() {
        audioPlayer?.pause()
        mediaPlayer?.pause()
        isPlaying = false
        following?.cancel()
        position = currentTime()
    }

    func stop() {
        following?.cancel()
        following = nil
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        audioPlayer?.stop()
        audioPlayer = nil
        mediaPlayer?.pause()
        mediaPlayer = nil
        mediaDuration = nil
        activeURL = nil
        isPlaying = false
        position = nil
    }

    private func currentTime() -> TimeInterval? {
        if let audioPlayer { return audioPlayer.currentTime }
        if let mediaPlayer {
            let seconds = mediaPlayer.currentTime().seconds
            if seconds.isFinite && seconds >= 0 { return seconds }
        }
        return position
    }

    /// Reads the player's place twenty times a second, which is finer than a word.
    private func follow() {
        following?.cancel()
        following = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.isPlaying, (self.audioPlayer != nil || self.mediaPlayer != nil) else { return }
                self.position = self.currentTime()
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in self.stop() }
    }
}

private struct SummarySheetItem: Identifiable {
    let id = UUID()
    let summary: MeetingSummary
}

private struct TakeSummarySheet: View {
    let summary: MeetingSummary
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if !summary.overview.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Overview")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Text(summary.overview)
                                .font(Theme.page)
                                .lineSpacing(Theme.leading)
                                .textSelection(.enabled)
                        }
                    }
                    bulletSection("Decisions", items: summary.decisions, symbol: "checkmark.seal")
                    bulletSection("Action Items", items: summary.actionItems, symbol: "checklist")
                    bulletSection("Open Questions", items: summary.openQuestions, symbol: "questionmark.circle")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Theme.margin)
                .padding(.vertical, 16)
            }
            .navigationTitle("Summary")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc") {
                        Clipboard.copy(summary.markdown)
                        copied = true
                        Task {
                            try? await Task.sleep(for: .milliseconds(1200))
                            copied = false
                        }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 12) {
                        ShareLink(item: summary.markdown)
                        Button("Done", systemImage: "checkmark") { dismiss() }
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    @ViewBuilder
    private func bulletSection(_ title: String, items: [String], symbol: String) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Label(title, systemImage: symbol)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("•").foregroundStyle(.tertiary)
                        Text(item)
                            .font(.body)
                            .textSelection(.enabled)
                    }
                }
            }
        }
    }
}
