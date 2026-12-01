import AVFoundation
import SwiftUI

/// One take on its own page: the words, to read, send on and fix; and the
/// recording behind them, to hear what was really said.
///
/// The words and the sound are one thing here. Play the take and each word
/// turns to full ink as it is spoken; tap any word and the take plays from it.
/// So a word the model misheard is one tap from the truth.
struct TakeView: View {
    let id: Take.ID
    @Environment(TakeStore.self) private var store
    @Environment(Dictation.self) private var dictation
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var loaded = false
    @State private var editing = false
    @State private var player = AudioPlayer()
    @State private var timeline: WordTimeline?
    @State private var confirmsDelete = false
    @State private var confirmsWritingAgain = false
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
    }

    @ToolbarContentBuilder private func toolbar(_ take: Take) -> some ToolbarContent {
        ToolbarItem(placement: .principal) {
            VStack(spacing: 1) {
                Text(take.recordedAt.formatted(.dateTime.weekday(.wide).hour().minute()))
                    .font(.subheadline)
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
                Button(player.isPlaying ? "Pause" : "Play", systemImage: player.isPlaying ? "pause.fill" : "play.fill") {
                    player.toggle(audio)
                }
            }
        }
        ToolbarSpacer(.flexible, placement: .bottomBar)
        ToolbarItemGroup(placement: .bottomBar) {
            if take.hasWords {
                Button("Copy", systemImage: "doc.on.doc") {
                    var current = take
                    current.text = text
                    dictation.copy(current)
                }
                ShareLink(item: text)
            }
            Menu("More", systemImage: "ellipsis") {
                if store.audioURL(for: take) != nil, take.state != .writing {
                    Button("Write Again", systemImage: "arrow.clockwise") { confirmsWritingAgain = true }
                }
                Button("Delete", systemImage: "trash", role: .destructive) { confirmsDelete = true }
            }
            // Asked where the question was asked: at the button, by the thumb.
            .confirmationDialog("Delete this take?", isPresented: $confirmsDelete, titleVisibility: .visible) {
                Button("Delete Take", role: .destructive) {
                    player.stop()
                    store.delete(id)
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
                    .lineSpacing(Theme.leading)
                    .scrollContentBackground(.hidden)
                    .padding(.horizontal, Theme.margin - 5)
                    .padding(.top, 8)
            } else {
                Reader(
                    text: text,
                    // Before the take is played every word is in full ink.
                    spoken: player.position.flatMap { position in timeline.map { $0.spoken(by: position) } },
                    tappable: timeline != nil && store.audioURL(for: take) != nil
                ) { word in
                    guard let timeline, let audio = store.audioURL(for: take) else { return }
                    player.play(audio, from: timeline.start(of: word))
                }
            }
        case .writing:
            status { WritingLine() }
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
            .padding(.top, 16)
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
        timeline = WordTimeline(shown: Reading.words(text), heard: store.times(for: id))
    }

    private func details(_ take: Take) -> String {
        var parts: [String] = []
        if take.duration > 0 { parts.append(Take.clock(take.duration)) }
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
    let text: String
    let spoken: Int?
    let tappable: Bool
    let hear: (Int) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let lines = Reading.lines(text)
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
            result += run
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
@MainActor
@Observable
final class AudioPlayer: NSObject, AVAudioPlayerDelegate {
    private(set) var isPlaying = false
    /// Seconds into the recording, while it plays or is paused part-way;
    /// `nil` before it is played and after it ends.
    private(set) var position: TimeInterval?
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var following: Task<Void, Never>?

    func toggle(_ url: URL) {
        if isPlaying {
            pause()
        } else {
            play(url, from: position ?? 0)
        }
    }

    func play(_ url: URL, from start: TimeInterval) {
        if player == nil {
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
            try? AVAudioSession.sharedInstance().setActive(true)
            guard let made = try? AVAudioPlayer(contentsOf: url) else { return }
            made.delegate = self
            player = made
        }
        guard let player else { return }
        player.currentTime = min(max(start, 0), max(player.duration - 0.05, 0))
        player.play()
        isPlaying = true
        position = player.currentTime
        follow()
    }

    func pause() {
        player?.pause()
        isPlaying = false
        following?.cancel()
        position = player?.currentTime
    }

    func stop() {
        following?.cancel()
        following = nil
        player?.stop()
        player = nil
        isPlaying = false
        position = nil
    }

    /// Reads the player's place twenty times a second, which is finer than a word.
    private func follow() {
        following?.cancel()
        following = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, let player = self.player, self.isPlaying else { return }
                self.position = player.currentTime
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in self.stop() }
    }
}
