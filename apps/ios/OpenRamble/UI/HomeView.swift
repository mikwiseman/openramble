import SwiftUI
import UniformTypeIdentifiers

/// The one page: everything you have said, newest at the bottom by your thumb,
/// and the Liquid Glass record control floating effortlessly above your words.
struct HomeView: View {
    @Environment(Dictation.self) private var dictation
    @Environment(TakeStore.self) private var store
    @State private var path: [Take.ID] = []
    @State private var showsSettings = false
    @State private var choosesFile = false

    var body: some View {
        NavigationStack(path: $path) {
            ZStack {
                TakeList()
                    .opacity(dictation.isRecording ? 0 : 1)
                    .allowsHitTesting(!dictation.isRecording)
                    .accessibilityHidden(dictation.isRecording)

                if dictation.isRecording {
                    VStack(spacing: 24) {
                        HStack(spacing: 8) {
                            Circle()
                                .fill(Theme.recording)
                                .frame(width: 8, height: 8)
                            Text("Listening")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .glassEffect(.regular, in: .capsule)

                        VoiceView(levels: dictation.levels)
                            .frame(height: 140)
                            .padding(.horizontal, Theme.margin)
                    }
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 16) {
                    NoticeView()
                    RecordControls()
                }
                .padding(.top, 12)
                .padding(.bottom, 8)
            }
            .animation(.smooth(duration: 0.35), value: dictation.isRecording)
            .background(Color(.systemBackground))
            .navigationDestination(for: Take.ID.self) { id in
                TakeView(id: id)
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    HStack(spacing: 7) {
                        BrandMarkGlyph(size: 16)
                            .foregroundStyle(.primary)
                        Text("OpenRamble")
                            .font(.system(.headline, design: .serif))
                            .tracking(-0.3)
                            .lineLimit(1)
                    }
                    .fixedSize()
                    .opacity(dictation.isRecording ? 0.35 : 1)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("OpenRamble")
                }
                .sharedBackgroundVisibility(.hidden)

                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Open Audio File", systemImage: "waveform") { choosesFile = true }
                        Button("Settings", systemImage: "gearshape") { showsSettings = true }
                    } label: {
                        Label("More", systemImage: "ellipsis")
                    }
                    .disabled(dictation.isRecording)
                }
            }
            .sheet(isPresented: $showsSettings) {
                SettingsView()
            }
            .fileImporter(isPresented: $choosesFile, allowedContentTypes: [.audio]) { result in
                guard case let .success(url) = result else { return }
                Task { await dictation.open(file: url) }
            }
        }
        .sensoryFeedback(trigger: dictation.isRecording) { _, recording in
            recording ? .start : .stop
        }
        .sensoryFeedback(.success, trigger: dictation.wordsArrived)
    }
}

/// Takes grouped by day, in the person's own serif words.
struct TakeList: View {
    @Environment(TakeStore.self) private var store
    @Environment(Dictation.self) private var dictation
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    private var shown: [Take] {
        store.takes.filter { $0.id != dictation.recordingID }
    }

    var body: some View {
        let takes = shown
        if takes.isEmpty {
            EmptyPage()
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 34) {
                    ForEach(Self.days(takes), id: \.day) { group in
                        VStack(alignment: .leading, spacing: 22) {
                            HStack(spacing: 10) {
                                Text(Self.title(for: group.day))
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .accessibilityAddTraits(.isHeader)
                                Rectangle()
                                    .fill(Theme.hairline(for: colorScheme, increasedContrast: contrast == .increased))
                                    .frame(height: GlassTokens.Stroke.hairline)
                                    .accessibilityHidden(true)
                            }

                            ForEach(group.takes) { take in
                                NavigationLink(value: take.id) {
                                    TakeRow(take: take)
                                }
                                .buttonStyle(.plain)
                                .id(take.id)
                            }
                        }
                    }
                }
                .padding(.horizontal, Theme.margin)
                .padding(.top, 14)
                .padding(.bottom, 28)
            }
            .defaultScrollAnchor(.bottom)
            .defaultScrollAnchor(.bottom, for: .sizeChanges)
        }
    }

    struct Day {
        let day: Date
        let takes: [Take]
    }

    nonisolated static func days(_ takes: [Take], calendar: Calendar = .current) -> [Day] {
        var groups: [Day] = []
        for take in takes {
            let day = calendar.startOfDay(for: take.recordedAt)
            if groups.last?.day == day {
                groups[groups.count - 1] = Day(day: day, takes: groups[groups.count - 1].takes + [take])
            } else {
                groups.append(Day(day: day, takes: [take]))
            }
        }
        return groups
    }

    nonisolated static func title(for day: Date, calendar: Calendar = .current, now: Date = .now) -> String {
        if calendar.isDateInToday(day) { return "Today" }
        if calendar.isDateInYesterday(day) { return "Yesterday" }
        let sameYear = calendar.isDate(day, equalTo: now, toGranularity: .year)
        return day.formatted(sameYear
            ? .dateTime.weekday(.wide).day().month(.wide)
            : .dateTime.day().month(.wide).year())
    }
}

/// Before the first take: serene typographic invitation.
struct EmptyPage: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Image(systemName: "waveform")
                        .font(.system(size: 26, weight: .light))
                        .foregroundStyle(.secondary)
                        .frame(width: 56, height: 56)
                        .background(Theme.recessed(for: colorScheme), in: Circle())
                        .padding(.bottom, 4)
                        .accessibilityHidden(true)

                    Text("Say anything.")
                        .font(Theme.display)
                        .tracking(-0.7)
                        .fixedSize(horizontal: false, vertical: true)

                    Text("Tap the button and talk. Your words appear here, written on this iPhone, and are copied, ready to paste.")
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, Theme.margin)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }
}

/// One take in the list: caption with one-tap Copy pill and editorial serif body.
struct TakeRow: View {
    @Environment(Dictation.self) private var dictation
    @Environment(\.colorScheme) private var colorScheme
    let take: Take
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .center, spacing: 8) {
                Text(take.caption)
                    .font(Theme.caption)
                    .foregroundStyle(.secondary)

                Spacer(minLength: 8)

                if take.hasWords {
                    Button {
                        dictation.copy(take)
                        copied = true
                        Task {
                            try? await Task.sleep(for: .milliseconds(1200))
                            copied = false
                        }
                    } label: {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(copied ? Theme.success : .secondary)
                            .contentTransition(.symbolEffect(.replace))
                            .frame(width: 28, height: 28)
                            .background(
                                copied
                                    ? Theme.success.opacity(colorScheme == .dark ? 0.20 : 0.12)
                                    : Theme.recessed(for: colorScheme),
                                in: Circle()
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Copy")
                }
            }

            content
                .transition(.blurReplace)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
        .animation(.smooth(duration: 0.45), value: take.state)
        .contextMenu {
            if take.hasWords {
                Button("Copy", systemImage: "doc.on.doc") { dictation.copy(take) }
                ShareLink(item: take.text)
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch take.state {
        case .written:
            Text(take.text)
                .font(Theme.words)
                .lineSpacing(Theme.leading)
                .lineLimit(12)
                .foregroundStyle(.primary)
        case .writing:
            WritingLine()
        case .silent:
            Text("No words heard.")
                .font(Theme.words.italic())
                .foregroundStyle(.tertiary)
        case .failed:
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text("Not written.")
                    .font(Theme.words.italic())
                    .foregroundStyle(.secondary)
                Button("Try again") { Task { await dictation.write(take.id) } }
                    .font(.callout.weight(.medium))
            }
        }
    }
}

/// "Writing", breathing quietly while the engine works.
struct WritingLine: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Text("Writing…")
            .font(Theme.words.italic())
            .foregroundStyle(.secondary)
            .phaseAnimator([0.35, 0.9]) { view, opacity in
                view.opacity(reduceMotion ? 0.6 : opacity)
            } animation: { _ in
                .easeInOut(duration: 0.8)
            }
    }
}
