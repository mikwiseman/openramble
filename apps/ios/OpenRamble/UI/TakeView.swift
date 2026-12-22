import AVFoundation
import DictationCore
import LocalASR
import OpenRambleKit
import SwiftUI
#if canImport(Translation)
import Translation
#endif

/// One take on its own page: the words to read, send on, and refine, set as
/// large as their length allows; with the recording behind them.
///
/// The words and the sound are one thing here. Play the take and each word
/// turns from grey to ink as it is spoken; tap any word and the take plays from it.
/// So a word the model misheard is one tap from the truth.
struct TakeView: View {
    let id: Take.ID
    var initialSeekSeconds: TimeInterval? = nil
    @Environment(TakeStore.self) private var store
    @Environment(Dictation.self) private var dictation
    @Environment(DiarizationSetup.self) private var diarization
    @Environment(WordBook.self) private var wordBook
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var text = ""
    @State private var loaded = false
    @State private var editing = false
    @State private var player = AudioPlayer()
    @State private var lines: [Reading.Line] = []
    @State private var timeline: WordTimeline?
    @State private var confirmsDelete = false
    @State private var confirmsWritingAgain = false
    @State private var confirmsDiscardContinuation = false
    @State private var copied = false
    @State private var shareItem: TakeShareItem?
    @State private var workingIntelligence = false
    @State private var shapingInFlight = false
    @State private var previousBeforeRewrite: String?
    @State private var lastTransformWasSpeakers = false
    @State private var activeSummary: MeetingSummary?
    @State private var blendedNotesMarkdown: String?
    @State private var notesExpanded = false
    @State private var newNoteDraft = ""
    @State private var showsTranslation = false
    @State private var fixingWord: WordFixSheetItem?
    @State private var intelligenceError: String?
    @FocusState private var editorFocused: Bool

    var body: some View {
        if let take = store.take(id) {
            if take.voiceLockSuppressed == true {
                ContentUnavailableView("Your voice wasn’t heard", systemImage: "lock")
            } else {
                page(take)
            }
        } else {
            Text("Deleted")
                .typeset(Bauspiel.Typography.title)
                .foregroundStyle(Bauspiel.Palette.grey)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background { NeutralSurface() }
        }
    }

    private func page(_ take: Take) -> some View {
        let continuing = dictation.isRecordingContinuation(of: take.id)
        let writingContinuation = dictation.isWritingContinuation(of: take.id)
        return content(take, continuing: continuing, writingContinuation: writingContinuation)
            .privacySensitive()
            .background { NeutralSurface() }
            .navigationBarTitleDisplayMode(.inline)
            .navigationBarBackButtonHidden(continuing)
            .onAppear {
                guard !loaded else { return }
                text = take.text
                loaded = true
                align()
                if let seek = initialSeekSeconds, let audio = store.audioURL(for: take) {
                    player.play(audio, from: seek)
                }
            }
            .onChange(of: take.text) { _, written in
                // The words arrived, were continued, or were written again while this page was open.
                guard !editing else { return }
                text = written
                align()
            }
            // Continued from outside, by the control or a shortcut: what is
            // being said now is under whatever was open here.
            .onChange(of: continuing) { _, live in
                if live { closeWhatCoversTheTake() }
            }
            .onChange(of: take.duration) { _, _ in
                guard !editing else { return }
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
                if editing { save() }
            }
            .toolbar { toolbar(take, continuing: continuing) }
            .toolbar(editing || continuing || writingContinuation ? .hidden : .visible, for: .bottomBar)
            .overlay(alignment: .bottom) {
                if !continuing {
                    NoticeView(detail: writingContinuation ? nil : take.state).padding(.bottom, 12)
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                banner(for: take, continuing: continuing, writingContinuation: writingContinuation)
                    .animation(reduceMotion ? nil : Bauspiel.Motion.capsuleIn, value: workingIntelligence)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if continuing {
                    RecordingDock()
                } else if take.state == .written, !editing, !writingContinuation, take.hasWords {
                    shapeItBar(for: take)
                }
            }
            .animation(reduceMotion ? nil : Bauspiel.Motion.move, value: continuing)
            .sheet(item: $shareItem) { item in
                TakeShareSheet(item: item)
            }
            .sheet(item: Binding(
                get: { blendedNotesMarkdown.map { BlendedNotesSheetItem(markdown: $0) } },
                set: { if $0 == nil { blendedNotesMarkdown = nil } }
            )) { item in
                BlendedNotesSheet(markdown: item.markdown)
            }
            .modifier(OfflineTranslationModifier(isPresented: $showsTranslation, text: activeDisplayText(for: take)))
            .sheet(item: Binding(
                get: { activeSummary.map { SummarySheetItem(summary: $0) } },
                set: { if $0 == nil { activeSummary = nil } }
            )) { item in
                TakeSummarySheet(summary: item.summary)
            }
            .sheet(item: $fixingWord) { item in
                WordFixSheet(
                    item: item,
                    hasAudio: store.audioURL(for: take) != nil,
                    onReplay: {
                        if let audio = store.audioURL(for: take) {
                            player.playSlice(audio, range: item.slice)
                        }
                    },
                    onSave: { written, replaceAll, always in
                        applyWordFix(item: item, written: written, replaceAll: replaceAll, always: always)
                    }
                )
            }
            .confirmationDialog(
                "Discard the new recording?",
                isPresented: $confirmsDiscardContinuation,
                titleVisibility: .visible
            ) {
                Button("Discard New Part", role: .destructive) {
                    dictation.discardPendingContinuation(take.id)
                }
            } message: {
                Text("Your earlier dictation and its audio stay untouched.")
            }
            .userActivity(KeyboardBridge.handoffActivityType, isActive: take.hasWords) { activity in
                activity.title = String(localized: "Ramble dictation")
                activity.isEligibleForHandoff = true
                activity.userInfo = ["text": text]
            }
    }

    /// One line above the words while a rewrite works, after it, when a
    /// continuation awaits retry, or when something failed.
    @ViewBuilder private func banner(
        for take: Take,
        continuing: Bool,
        writingContinuation: Bool
    ) -> some View {
        if workingIntelligence {
            bannerRow {
                SignView(sign: .writing, size: 16)
                Text("Working on this \(DeviceName.current)")
                    .typeset(Bauspiel.Typography.smallLabel)
                    .foregroundStyle(Bauspiel.Palette.ink)
                Spacer(minLength: 0)
            }
        } else if !continuing, dictation.wasInterrupted(take.id), take.pendingContinuation == nil || !dictation.isModelOpen {
            bannerRow {
                SignView(sign: .needsYou, size: 16)
                Text("Interrupted dictation")
                    .typeset(Bauspiel.Typography.note)
                    .foregroundStyle(Bauspiel.Palette.ink)
                Spacer(minLength: 8)
                closeButton { dictation.dismissInterrupted(take.id) }
            }
        } else if !continuing, !writingContinuation, take.pendingContinuation != nil {
            bannerRow {
                SignView(sign: .needsYou, size: 16)
                Text("New part saved, not written yet.")
                    .typeset(Bauspiel.Typography.note)
                    .foregroundStyle(Bauspiel.Palette.ink)
                Spacer(minLength: 8)
                Button("Try again") {
                    Task { await dictation.retryContinuation(take.id) }
                }
                .buttonStyle(.quiet)
                closeButton { confirmsDiscardContinuation = true }
            }
        } else if let original = previousBeforeRewrite, !lastTransformWasSpeakers {
            bannerRow {
                Text("Reworded.")
                    .typeset(Bauspiel.Typography.note)
                    .foregroundStyle(Bauspiel.Palette.ink)
                Spacer(minLength: 8)
                Button("Show original") {
                    text = original
                    previousBeforeRewrite = nil
                    lastTransformWasSpeakers = false
                    save()
                    align()
                }
                .buttonStyle(.quiet)
                closeButton {
                    previousBeforeRewrite = nil
                    lastTransformWasSpeakers = false
                }
            }
        } else if let err = intelligenceError {
            bannerRow {
                SignView(sign: .needsYou, size: 16)
                Text(err)
                    .typeset(Bauspiel.Typography.note)
                    .foregroundStyle(Bauspiel.Palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                closeButton { intelligenceError = nil }
            }
        }
    }

    private func bannerRow(@ViewBuilder _ content: () -> some View) -> some View {
        HStack(spacing: 8) { content() }
            .padding(.leading, 16)
            .padding(.trailing, 4)
            .frame(minHeight: Bauspiel.Size.control)
            .background(Bauspiel.Palette.soft, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous))
            .padding(.horizontal, 12)
            .padding(.bottom, 4)
            .transition(.opacity)
    }

    private func closeButton(_ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image("ic-close-16")
                .foregroundStyle(Bauspiel.Palette.ink)
                .frame(width: Bauspiel.Size.target, height: Bauspiel.Size.target)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Close")
    }

    private func closeWhatCoversTheTake() {
        shareItem = nil
        fixingWord = nil
        activeSummary = nil
        blendedNotesMarkdown = nil
        confirmsDelete = false
        confirmsWritingAgain = false
    }

    @ToolbarContentBuilder private func toolbar(_ take: Take, continuing: Bool) -> some ToolbarContent {
        ToolbarItem(placement: .principal) {
            let facts = continuing ? [String(localized: "Continuing")] : details(take)
            VStack(spacing: 0) {
                Text(take.recordedAt.formatted(.dateTime.weekday(.wide).hour().minute()))
                    .typeset(Bauspiel.Typography.labelCompact)
                    .foregroundStyle(Bauspiel.Palette.ink)
                // Where the line is too long for the bar, as in Greek or
                // German, the last facts give way whole rather than end in
                // "…": the writing time first. VoiceOver still reads them all.
                ViewThatFits(in: .horizontal) {
                    ForEach((1...max(facts.count, 1)).reversed(), id: \.self) { count in
                        Text(Array(facts.prefix(count)).dotted)
                    }
                }
                .typeset(Bauspiel.Typography.meta)
                .foregroundStyle(Bauspiel.Palette.grey)
                .accessibilityLabel(facts.dotted)
            }
            .lineLimit(1)
            .accessibilityElement(children: .combine)
        }
        if take.state == .written, !continuing, take.pendingContinuation == nil {
            ToolbarItem(placement: .topBarTrailing) {
                if editing {
                    Button { endEditing() } label: { Label("Done", image: "il-check") }
                } else {
                    Button { beginEditing() } label: {
                        Label { Text("Edit") } icon: { Image("il-edit") }
                    }
                }
            }
        }
        if take.hasWords {
            ToolbarItem(placement: .bottomBar) {
                Button {
                    var current = take
                    current.text = activeDisplayText(for: take)
                    dictation.copy(current)
                    copied = true
                    Task {
                        try? await Task.sleep(for: .seconds(Bauspiel.Motion.Seconds.copiedHold))
                        copied = false
                    }
                } label: {
                    Label {
                        Text(copied ? "Copied" : "Copy")
                    } icon: {
                        if copied {
                            Sign.done.image(size: 20).renderingMode(.original)
                        } else {
                            Tool.image("il-copy")
                        }
                    }
                }
            }
            ToolbarSpacer(.fixed, placement: .bottomBar)
        }
        if dictation.canContinue(take), !workingIntelligence {
            ToolbarItem(placement: .bottomBar) {
                Button { startContinuing(take) } label: {
                    Label("Continue", systemImage: "waveform.badge.plus")
                }
                .accessibilityHint("Records more audio onto the end of this dictation.")
            }
            ToolbarSpacer(.fixed, placement: .bottomBar)
        }
        ToolbarItemGroup(placement: .bottomBar) {
            if let audio = store.audioURL(for: take) {
                Button {
                    player.toggle(audio)
                } label: {
                    Label {
                        Text(player.isPlaying ? "Pause" : "Play")
                    } icon: {
                        Image(player.isPlaying ? "il-pause" : "il-play")
                    }
                }
            }
            if take.hasWords || store.audioURL(for: take) != nil {
                Button {
                    openShare(take)
                } label: {
                    Label { Text("Share") } icon: { Tool.image("il-share") }
                }
            }
            Menu {
                Section {
                    if store.audioURL(for: take) != nil, take.state != .writing, take.pendingContinuation == nil {
                        Button {
                            confirmsWritingAgain = true
                        } label: {
                            Label { Text("Transcribe again") } icon: { Image("il-voice") }
                        }
                    }
                    if take.hasWords, OnDeviceIntelligence.isAvailable {
                        Menu {
                            ForEach(OnDeviceIntelligence.RewritePreset.allCases) { preset in
                                Button(preset.title) {
                                    Task { await runRewrite(preset) }
                                }
                            }
                        } label: {
                            Label { Text("Reword") } icon: { Image("il-edit") }
                        }
                        .disabled(workingIntelligence)
                        Button {
                            Task { await runSummarize() }
                        } label: {
                            Label { Text("Summarize") } icon: { Image("il-words") }
                        }
                        .disabled(workingIntelligence)
                    }
                    if let audio = store.audioURL(for: take), diarization.isReady, take.state == .written {
                        Button { Task { await runDiarization(audio: audio) } } label: {
                            Label { Text("Identify speakers") } icon: { Image("il-meeting") }
                        }
                        .disabled(workingIntelligence)
                    }
                    #if canImport(Translation)
                    if take.hasWords {
                        Button { showsTranslation = true } label: {
                            Label("Translate", systemImage: "translate")
                        }
                    }
                    #endif
                    if take.hasWords {
                        Button { exportMarkdown(take) } label: {
                            Label("Export as Markdown", systemImage: "doc.text")
                        }
                    }
                    if let original = previousBeforeRewrite {
                        Button {
                            text = original
                            previousBeforeRewrite = nil
                            lastTransformWasSpeakers = false
                            save()
                            align()
                        } label: {
                            Label { Text("Show original") } icon: { Image("il-undo") }
                        }
                    }
                }
                Section {
                    Button(role: .destructive) { confirmsDelete = true } label: {
                        Label { Text("Delete") } icon: { Tool.image("il-delete") }
                    }
                }
            } label: {
                Label { Text("More") } icon: { Image("il-more") }
            }
            // Asked where the question was asked: at the button, by the thumb.
            .confirmationDialog("Delete this dictation?", isPresented: $confirmsDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) {
                    player.stop()
                    dictation.delete(id)
                    dismiss()
                }
            } message: {
                Text(verbatim: take.recordedAt.formatted(date: .abbreviated, time: .shortened))
                Text("The text and its audio are deleted from this \(DeviceName.current).")
            }
            .confirmationDialog("Transcribe this dictation again?", isPresented: $confirmsWritingAgain, titleVisibility: .visible) {
                Button("Transcribe again") {
                    player.stop()
                    Task { await dictation.writeAgain(id) }
                }
            } message: {
                Text("Ramble listens to the audio again. The new text replaces this one, including your edits.")
            }
        }
    }

    @ViewBuilder private func content(
        _ take: Take,
        continuing: Bool,
        writingContinuation: Bool
    ) -> some View {
        let role = WordsSize.for(text).role
        if continuing {
            ListeningPage()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if writingContinuation {
            ContinuationWritingReader(
                existing: dictation.coverHistoryText ? "" : text,
                progressLabel: WritingLine.label(for: dictation.progress[take.id]),
                draft: dictation.coverHistoryText || !dictation.showWordsWhileTalking ? nil : dictation.drafts[take.id]
            )
        } else {
            switch take.state {
            case .written:
                if editing {
                    TextEditor(text: $text)
                        .focused($editorFocused)
                        .typeset(role)
                        .foregroundStyle(Bauspiel.Palette.ink)
                        .tint(Bauspiel.Palette.ink)
                        .scrollContentBackground(.hidden)
                        .padding(.horizontal, Self.margin - 5)
                        .padding(.top, 10)
                        .frame(maxWidth: 680)
                        .frame(maxWidth: .infinity)
                } else {
                    VStack(spacing: 0) {
                        if take.hasFlags || player.isPlaying {
                            momentFlagsBar(for: take)
                        }
                        if let shaped = take.shapedText, !shaped.isEmpty {
                            ScrollView {
                                VStack(alignment: .leading, spacing: 14) {
                                    HStack(spacing: 8) {
                                        Text(shapeRecipeDisplayTitle(for: take.shapeRecipeID))
                                            .typeset(Bauspiel.Typography.smallLabel)
                                            .foregroundStyle(Bauspiel.Palette.onInk)
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 4)
                                            .background(Bauspiel.Palette.ink, in: Capsule())
                                        Button("Show original") {
                                            dictation.revertShape(take.id)
                                        }
                                        .typeset(Bauspiel.Typography.smallLabel)
                                        .foregroundStyle(Bauspiel.Palette.grey)
                                        Spacer(minLength: 0)
                                    }
                                    Text(shaped)
                                        .typeset(WordsSize.for(shaped).role)
                                        .foregroundStyle(Bauspiel.Palette.ink)
                                        .inItsOwnDirection(shaped)
                                        .textSelection(.enabled)
                                    remindersSection(for: take)
                                    hybridNotesSection(for: take)
                                }
                                .frame(maxWidth: 680, alignment: .leading)
                                .padding(.horizontal, Self.margin)
                                .padding(.top, 16)
                                .padding(.bottom, 32)
                            }
                            .frame(maxWidth: .infinity)
                        } else {
                            Reader(
                                lines: lines,
                                role: role,
                                // Before the take is played every word is in full ink.
                                spoken: player.position.flatMap { position in timeline.map { $0.spoken(by: position) } },
                                tappable: timeline != nil && store.audioURL(for: take) != nil,
                                footer: {
                                    VStack(alignment: .leading, spacing: 12) {
                                        remindersSection(for: take)
                                        hybridNotesSection(for: take)
                                    }
                                }
                            ) { word in
                                openWordFix(word, for: take)
                            }
                            .frame(maxWidth: 680)
                            .frame(maxWidth: .infinity)
                        }
                    }
                }
            case .writing:
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        WritingStatus(title: WritingLine.label(for: dictation.progress[take.id]))
                        if let draft = dictation.drafts[take.id], !draft.isEmpty {
                            Text(draft)
                                .typeset(WordsSize.for(draft).role)
                                .foregroundStyle(Bauspiel.Palette.grey)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, Self.margin)
                    .padding(.top, 16)
                    .padding(.bottom, 32)
                }
            case .silent where take.leftOutByLock:
                status {
                    Text("Your voice wasn’t heard")
                        .typeset(Bauspiel.Typography.heading)
                        .foregroundStyle(Bauspiel.Palette.grey)
                    Button("Try again") { Task { await dictation.write(take.id) } }
                        .prominentGlassAction()
                        .padding(.top, 8)
                }
            case .silent:
                status {
                    Text("No speech detected")
                        .typeset(Bauspiel.Typography.heading)
                        .foregroundStyle(Bauspiel.Palette.grey)
                    Text("No words were heard in this recording.")
                        .typeset(Bauspiel.Typography.note)
                        .foregroundStyle(Bauspiel.Palette.grey)
                }
            case let .failed(reason):
                status {
                    HStack(spacing: 8) {
                        SignView(sign: .needsYou, size: 20)
                        Text("Couldn’t write this dictation")
                            .typeset(Bauspiel.Typography.heading)
                            .foregroundStyle(Bauspiel.Palette.ink)
                    }
                    Text(reason)
                        .typeset(Bauspiel.Typography.note)
                        .foregroundStyle(Bauspiel.Palette.grey)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Try again") { Task { await dictation.write(take.id) } }
                        .prominentGlassAction()
                        .padding(.top, 8)
                }
            }
        }
    }

    private func startContinuing(_ take: Take) {
        player.stop()
        if editing { endEditing() }
        previousBeforeRewrite = nil
        intelligenceError = nil
        Task { await dictation.continueRecording(take.id) }
    }

    private func activeDisplayText(for take: Take) -> String {
        if let shaped = take.shapedText, !shaped.isEmpty {
            return shaped
        }
        return text
    }

    private func shapeRecipeDisplayTitle(for recipeID: String?) -> String {
        Self.shapes.first { $0.recipe?.recipeID == recipeID }?.title ?? String(localized: "Reworded")
    }

    private static let shapes: [(title: String, recipe: ShapeRecipe?)] = [
        (String(localized: "Original"), nil),
        (String(localized: "Bullets"), .bullets),
        (String(localized: "Tasks"), .actionItems),
        (String(localized: "Email"), .email),
        (String(localized: "Shorten"), .shorten),
        (String(localized: "Spec"), .spec),
        (String(localized: "Post"), .post),
    ]

    /// Crisp Bauspiel bottom recipe pill bar (Two-Layer Ramble: Clean Verbatim always 1 tap away).
    private func shapeItBar(for take: Take) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(Array(Self.shapes.enumerated()), id: \.offset) { _, entry in
                    let isSelected: Bool = if let recipe = entry.recipe {
                        take.shapeRecipeID == recipe.recipeID && take.shapedText != nil
                    } else {
                        take.shapedText == nil
                    }
                    Button {
                        if let recipe = entry.recipe {
                            Task {
                                shapingInFlight = true
                                defer { shapingInFlight = false }
                                _ = await dictation.shapeTake(take.id, recipe: recipe)
                            }
                        } else {
                            dictation.revertShape(take.id)
                        }
                    } label: {
                        Text(entry.title)
                            .typeset(Bauspiel.Typography.smallLabel)
                            .foregroundStyle(isSelected ? Bauspiel.Palette.onInk : Bauspiel.Palette.ink)
                            .padding(.horizontal, 12)
                            .frame(minHeight: 32)
                            .background(isSelected ? Bauspiel.Palette.ink : Bauspiel.Palette.soft, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(shapingInFlight)
                }
            }
            .padding(.horizontal, Self.margin)
            .padding(.vertical, 8)
        }
        .background(Bauspiel.Palette.page.opacity(0.95))
    }

    /// Waveform timeline strip with vermilion/red Moment Flag markers and tappable seek chips.
    private func momentFlagsBar(for take: Take) -> some View {
        let flags = (take.momentFlags ?? []).sorted { $0.offsetSeconds < $1.offsetSeconds }
        let total = max(1, take.duration)
        let audio = store.audioURL(for: take)
        return VStack(alignment: .leading, spacing: 8) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Bauspiel.Palette.soft2)
                        .frame(height: 6)
                    if let pos = player.position {
                        Capsule()
                            .fill(Bauspiel.Palette.ink)
                            .frame(width: max(4, geo.size.width * CGFloat(min(1, max(0, pos / total)))), height: 6)
                    }
                    ForEach(flags) { flag in
                        let frac = CGFloat(flag.normalizedPosition(totalDuration: total))
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(Bauspiel.Brand.dot)
                            .frame(width: 4, height: 18)
                            .offset(x: max(0, min(geo.size.width - 4, geo.size.width * frac - 2)))
                    }
                }
                .frame(maxHeight: .infinity)
            }
            .frame(height: 22)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    if let pos = player.position {
                        Button {
                            _ = dictation.addMomentFlag(to: take.id, at: pos, label: nil)
                        } label: {
                            Label {
                                Text(verbatim: [String(localized: "Flag"), MomentFlag.formatTimestamp(pos)].dotted)
                            } icon: {
                                Image(systemName: "flag.fill")
                            }
                                .typeset(Bauspiel.Typography.meta)
                                .foregroundStyle(Bauspiel.Palette.onInk)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Bauspiel.Brand.dot, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    ForEach(flags) { flag in
                        Button {
                            if let audio {
                                player.play(audio, from: flag.offsetSeconds)
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Circle().fill(Bauspiel.Brand.dot).frame(width: 6, height: 6)
                                Text(flag.label.map { "\(flag.formattedTimestamp) · \($0)" } ?? flag.formattedTimestamp)
                                    .typeset(Bauspiel.Typography.meta)
                                    .foregroundStyle(Bauspiel.Palette.ink)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Bauspiel.Palette.soft, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(.horizontal, Self.margin)
        .padding(.vertical, 10)
        .frame(maxWidth: 680)
    }

    /// Detected spoken reminders ("Remind me to…") with 1-tap local Pin and Share.
    @ViewBuilder
    private func remindersSection(for take: Take) -> some View {
        let detected = SpokenReminderExtractor.extract(from: take.text)
        let pinned = take.pinnedReminders ?? []
        let pinnedTitles = Set(pinned.map { $0.title.lowercased() })
        let items: [SpokenReminder] = detected.map { item in
            var copy = item
            copy.isPinned = pinnedTitles.contains(item.title.lowercased())
            return copy
        }
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Reminders")
                    .typeset(Bauspiel.Typography.meta)
                    .foregroundStyle(Bauspiel.Palette.grey)
                ForEach(items) { reminder in
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(reminder.title)
                                .typeset(Bauspiel.Typography.note)
                                .foregroundStyle(Bauspiel.Palette.ink)
                            if let hint = reminder.timeHint {
                                Text(hint)
                                    .typeset(Bauspiel.Typography.meta)
                                    .foregroundStyle(Bauspiel.Palette.grey)
                            }
                        }
                        Spacer(minLength: 4)
                        Button {
                            dictation.togglePinnedReminder(reminder, on: take.id)
                        } label: {
                            Label(reminder.isPinned ? "Pinned" : "Pin", systemImage: reminder.isPinned ? "pin.fill" : "pin")
                                .typeset(Bauspiel.Typography.meta)
                                .foregroundStyle(reminder.isPinned ? Bauspiel.Palette.onInk : Bauspiel.Palette.ink)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(reminder.isPinned ? Bauspiel.Palette.ink : Bauspiel.Palette.soft2, in: Capsule())
                        }
                        .buttonStyle(.plain)

                        Button {
                            ShareSheetPresenter.shareSmartText(reminder.shareText)
                        } label: {
                            Image(systemName: "square.and.arrow.up")
                                .font(.caption)
                                .foregroundStyle(Bauspiel.Palette.ink)
                                .frame(width: 30, height: 30)
                                .background(Bauspiel.Palette.soft2, in: Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Share reminder")
                    }
                    .padding(10)
                    .background(Bauspiel.Palette.soft, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous))
                }
            }
            .padding(.top, 12)
        }
    }

    /// Collapsible In-Person Hybrid Meeting Notepad + 1-tap "Combine notes".
    private func hybridNotesSection(for take: Take) -> some View {
        let notes = take.manualNotes ?? []
        let canBlend = !notes.isEmpty || take.hasFlags
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button {
                    withAnimation(reduceMotion ? nil : Bauspiel.Motion.quick) {
                        notesExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: notesExpanded ? "chevron.down" : "chevron.right")
                            .font(.caption.weight(.semibold))
                        Text(verbatim: ([String(localized: "Notes")] + (notes.isEmpty ? [] : [notes.count.formatted()])).dotted)
                            .typeset(Bauspiel.Typography.smallLabel)
                    }
                    .foregroundStyle(Bauspiel.Palette.ink)
                }
                .buttonStyle(.plain)

                Spacer(minLength: 8)

                if canBlend {
                    Button("Combine notes") {
                        let blended = HybridTakeBlender.blend(take: take, timedWords: store.times(for: take.id))
                        blendedNotesMarkdown = blended.markdown
                    }
                    .typeset(Bauspiel.Typography.smallLabel)
                    .foregroundStyle(Bauspiel.Palette.onInk)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Bauspiel.Palette.ink, in: Capsule())
                    .buttonStyle(.plain)
                }
            }

            if notesExpanded {
                HStack(spacing: 8) {
                    TextField("Add a note…", text: $newNoteDraft)
                        .typeset(Bauspiel.Typography.note)
                        .submitLabel(.done)
                        .onSubmit { commitNote(to: take) }
                        .padding(.horizontal, 10)
                        .frame(minHeight: 38)
                        .background(Bauspiel.Palette.card, in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                    Button("Add") { commitNote(to: take) }
                        .buttonStyle(.soft)
                        .disabled(newNoteDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                ForEach(notes) { note in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(verbatim: "• \(note.text)")
                            .typeset(Bauspiel.Typography.note)
                            .foregroundStyle(Bauspiel.Palette.ink)
                        if let offset = note.offsetSeconds {
                            Text(verbatim: MomentFlag.formatTimestamp(offset))
                                .typeset(Bauspiel.Typography.meta)
                                .foregroundStyle(Bauspiel.Palette.grey)
                        }
                        Spacer(minLength: 4)
                        Button {
                            dictation.removeManualNote(note.id, from: take.id)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption2)
                                .foregroundStyle(Bauspiel.Palette.grey)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Delete")
                    }
                }
            }
        }
        .padding(12)
        .background(Bauspiel.Palette.soft, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous))
        .padding(.top, 12)
    }

    private func commitNote(to take: Take) {
        let trimmed = newNoteDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        dictation.addManualNote(trimmed, at: player.position, to: take.id)
        newNoteDraft = ""
    }

    private func exportMarkdown(_ take: Take) {
        if dictation.markdownVaultAutoExportEnabled, dictation.ghostModePolicy.allowsMarkdownVaultWrite {
            _ = try? MarkdownVaultExporter.exportToConfiguredFolder(
                take: take,
                config: dictation.markdownVaultConfig,
                ghostMode: dictation.ghostModePolicy
            )
        }
        if let url = try? MarkdownVaultExporter.stageMarkdownShareFile(for: take, config: dictation.markdownVaultConfig) {
            ShareSheetPresenter.present(items: [url])
        }
    }

    private func openShare(_ take: Take) {
        save()
        let audio = store.audioURL(for: take)
        let activeText = activeDisplayText(for: take)
        let trimmed = activeText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty, let audio {
            ShareSheetPresenter.shareTake(
                format: .audio,
                text: "",
                recordedAt: take.recordedAt,
                audioURL: audio,
                onFailure: { dictation.showMessage($0) }
            )
            return
        }
        shareItem = TakeShareItem(
            id: take.id,
            text: activeText,
            recordedAt: take.recordedAt,
            duration: take.duration,
            audioURL: audio
        )
    }

    static let margin: CGFloat = 20

    private func status(@ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) { content() }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(.horizontal, Self.margin)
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
        guard loaded, var edited = store.take(id), edited.pendingContinuation == nil,
              edited.state == .written, edited.text != text else { return }
        edited.text = text
        store.update(edited)
    }

    /// Finds when each word on the page was spoken.
    private func align() {
        lines = Reading.lines(text)
        timeline = WordTimeline(shown: Reading.words(text), heard: store.times(for: id))
    }

    private func openWordFix(_ wordIndex: Int, for take: Take) {
        let tokens = WordFix.tokens(in: text)
        guard tokens.indices.contains(wordIndex) else { return }
        let split = WordFix.stripPunctuation(tokens[wordIndex].text)
        let spoken = split.core.isEmpty ? tokens[wordIndex].text : split.core
        let duration = take.duration > 0 ? take.duration : nil
        let slice: Range<TimeInterval>
        if let timeline {
            slice = timeline.slice(of: wordIndex, duration: duration)
        } else {
            let raw = WordAudioSlice.estimateWordRange(
                wordIndex: wordIndex,
                in: text,
                start: 0,
                end: duration ?? 1
            )
            slice = WordAudioSlice.range(start: raw.lowerBound, end: raw.upperBound, duration: duration)
        }
        if let audio = store.audioURL(for: take) {
            player.playSlice(audio, range: slice)
        }
        fixingWord = WordFixSheetItem(
            wordIndex: wordIndex,
            spoken: spoken,
            occurrenceCount: WordFix.occurrenceCount(of: spoken, in: text),
            isOrdinary: OrdinaryWords.contains(spoken, in: text),
            slice: slice
        )
    }

    private func applyWordFix(item: WordFixSheetItem, written: String, replaceAll: Bool, always: Bool) {
        let cleanWritten = written.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanWritten.isEmpty else { return }
        if always { wordBook.add(spoken: item.spoken, written: cleanWritten) }
        text = replaceAll
            ? WordFix.rewriteAll(in: text, spoken: item.spoken, to: cleanWritten)
            : WordFix.rewrite(in: text, wordIndex: item.wordIndex, to: cleanWritten)
        save()
        align()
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
            lastTransformWasSpeakers = false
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
                        lines.append("\(Self.speakerName(prev)): \(buffer.joined(separator: " "))")
                        buffer = []
                    }
                    activeSpeaker = label
                    buffer.append(word.text)
                }
                if let prev = activeSpeaker, !buffer.isEmpty {
                    lines.append("\(Self.speakerName(prev)): \(buffer.joined(separator: " "))")
                }
                if !lines.isEmpty {
                    previousBeforeRewrite = text
                    lastTransformWasSpeakers = true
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

    /// "Speaker 2" in the language of the screen. The clustering names its
    /// voices "Speaker 1", "Speaker 2"; anything else is kept as it is.
    static func speakerName(_ id: String) -> String {
        guard id.hasPrefix("Speaker "), let number = Int(id.dropFirst("Speaker ".count)) else { return id }
        return String(localized: "Speaker \(number)")
    }

    /// The facts under a take's time, the most telling first.
    private func details(_ take: Take) -> [String] {
        var parts: [String] = []
        if take.duration >= 0.5 { parts.append(Take.length(take.duration)) }
        if take.hasWords {
            parts.append(String(localized: "\(take.wordCount) words"))
        }
        let speakerCount = Set((take.speakerSegments ?? []).map(\.speakerID)).count
        if speakerCount > 1 {
            parts.append(String(localized: "\(speakerCount) speakers"))
        }
        if take.source == .file { parts.append(String(localized: "From a file")) }
        if let seconds = take.writtenIn, take.state == .written {
            let took = Duration.milliseconds(Int((seconds * 1000).rounded())).formatted(
                .units(allowed: [.seconds], width: .condensedAbbreviated, fractionalPart: .show(length: 1)))
            parts.append(String(localized: "written in \(took)"))
        }
        return parts
    }
}

/// Keeps earlier words visible in ink while the newly recorded continuation
/// finishes writing beneath them.
private struct ContinuationWritingReader: View {
    let existing: String
    let progressLabel: String
    let draft: String?

    var body: some View {
        let role = WordsSize.for(TakeContinuation.joinText(existing: existing, addition: draft ?? "")).role
        let hasExisting = !existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        ScrollView {
            VStack(alignment: .leading, spacing: role.lineHeight * 0.75) {
                if hasExisting {
                    Text(existing)
                        .typeset(role)
                        .foregroundStyle(Bauspiel.Palette.ink)
                        .inItsOwnDirection(existing)
                }
                VStack(alignment: .leading, spacing: 12) {
                    WritingStatus(title: progressLabel)
                    if let draft, !draft.isEmpty {
                        Text(draft)
                            .typeset(role)
                            .foregroundStyle(Bauspiel.Palette.grey)
                            .inItsOwnDirection(draft)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, TakeView.margin)
            .padding(.top, 16)
            .padding(.bottom, 32)
        }
        .defaultScrollAnchor(.bottom)
    }
}

/// A take's words, set to be read and to be heard.
///
/// `spoken` is how many words the playback has reached; those are in full ink
/// and the rest are lighter. Without playback every word is in full ink.
private struct Reader<Footer: View>: View {
    let lines: [Reading.Line]
    let role: Bauspiel.Typography.Role
    let spoken: Int?
    let tappable: Bool
    @ViewBuilder let footer: () -> Footer
    let hear: (Int) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(lines) { line in
                        if line.words.isEmpty {
                            // The air between two paragraphs.
                            Color.clear.frame(height: role.lineHeight * 0.75)
                        } else {
                            ReaderLine(line: line, inked: inked(line), tappable: tappable)
                                .equatable()
                                .id(line.id)
                        }
                    }
                    footer()
                        .padding(.top, 16)
                }
                .typeset(role)
                .inItsOwnDirection(lines.first { !$0.words.isEmpty }?.words.joined(separator: " ") ?? "")
                .padding(.horizontal, TakeView.margin)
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
                withAnimation(reduceMotion ? nil : Bauspiel.Motion.move) {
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
            run.foregroundColor = offset < inked ? Bauspiel.Palette.ink : Bauspiel.Palette.grey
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
    @ObservationIgnored private var sliceStopTask: Task<Void, Never>?

    func toggle(_ url: URL) {
        sliceStopTask?.cancel()
        sliceStopTask = nil
        if isPlaying {
            pause()
        } else {
            play(url, from: position ?? 0)
        }
    }

    /// Plays a bounded slice (e.g. ~0.6s padded around a tapped word) and stops cleanly.
    func playSlice(_ url: URL, range: Range<TimeInterval>) {
        sliceStopTask?.cancel()
        sliceStopTask = nil
        let span = max(0.1, range.upperBound - range.lowerBound)
        play(url, from: range.lowerBound)
        sliceStopTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(Int((span * 1_000).rounded(.up))))
            guard !Task.isCancelled, let self else { return }
            self.pause()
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
        sliceStopTask?.cancel()
        sliceStopTask = nil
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

private struct BlendedNotesSheetItem: Identifiable {
    let id = UUID()
    let markdown: String
}

private struct BlendedNotesSheet: View {
    let markdown: String
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(markdown)
                    .typeset(Bauspiel.Typography.body)
                    .foregroundStyle(Bauspiel.Palette.ink)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(TakeView.margin)
            }
            .navigationTitle("Combined notes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .bottomBar) {
                    Button {
                        Clipboard.copy(markdown)
                        copied = true
                        Task {
                            try? await Task.sleep(for: .seconds(1))
                            copied = false
                        }
                    } label: {
                        Text(copied ? "Copied" : "Copy")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 12) {
                        Button("Share") {
                            ShareSheetPresenter.shareSmartText(markdown)
                        }
                        Button("Done") { dismiss() }
                    }
                }
            }
        }
        .tint(Bauspiel.Palette.ink)
        .presentationDetents([.medium, .large])
    }
}

private struct OfflineTranslationModifier: ViewModifier {
    @Binding var isPresented: Bool
    let text: String

    @ViewBuilder
    func body(content: Content) -> some View {
        #if canImport(Translation)
        content.translationPresentation(isPresented: $isPresented, text: text)
        #else
        content
        #endif
    }
}

private struct WordFixSheetItem: Identifiable {
    let id = UUID()
    let wordIndex: Int
    let spoken: String
    let occurrenceCount: Int
    let isOrdinary: Bool
    let slice: Range<TimeInterval>
}

private struct WordFixSheet: View {
    let item: WordFixSheetItem
    let hasAudio: Bool
    let onReplay: () -> Void
    let onSave: (_ written: String, _ replaceAll: Bool, _ always: Bool) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var written: String
    @State private var replaceAll: Bool
    @State private var always: Bool
    @FocusState private var isFocused: Bool

    init(
        item: WordFixSheetItem,
        hasAudio: Bool,
        onReplay: @escaping () -> Void,
        onSave: @escaping (_ written: String, _ replaceAll: Bool, _ always: Bool) -> Void
    ) {
        self.item = item
        self.hasAudio = hasAudio
        self.onReplay = onReplay
        self.onSave = onSave
        _written = State(initialValue: item.spoken)
        _replaceAll = State(initialValue: item.occurrenceCount > 1)
        // A word of the language is right in other places: fix it here only.
        _always = State(initialValue: !item.isOrdinary)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Fix word")
                        .typeset(Bauspiel.Typography.heading)
                        .foregroundStyle(Bauspiel.Palette.ink)
                    Text("Heard as \(item.spoken)")
                        .typeset(Bauspiel.Typography.note)
                        .foregroundStyle(Bauspiel.Palette.grey)
                }
                Spacer(minLength: 8)
                if hasAudio {
                    Button(action: onReplay) {
                        Label { Text("Hear again") } icon: { Image("il-play") }
                            .typeset(Bauspiel.Typography.smallLabel)
                    }
                    .buttonStyle(.quiet)
                }
            }

            FieldBlock(focused: isFocused) {
                TextField(
                    "Preferred spelling",
                    text: $written,
                    prompt: Text("Preferred spelling").foregroundStyle(Bauspiel.Palette.grey)
                )
                .focused($isFocused)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .onSubmit(commit)
            }

            if item.occurrenceCount > 1 {
                Toggle("Fix all matches (\(item.occurrenceCount))", isOn: $replaceAll)
                    .typeset(Bauspiel.Typography.note)
                    .tint(Bauspiel.Palette.ink)
            }

            Toggle("Always write it this way", isOn: $always)
                .typeset(Bauspiel.Typography.note)
                .tint(Bauspiel.Palette.ink)

            HStack(spacing: 10) {
                Button("Cancel") { dismiss() }
                    .buttonStyle(.quiet)
                Spacer(minLength: 0)
                Button("Save", action: commit)
                    .buttonStyle(.ink)
                    .disabled(written.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background { NeutralSurface() }
        .tint(Bauspiel.Palette.ink)
        .presentationDetents([.height(item.occurrenceCount > 1 ? 324 : 276), .medium])
        .presentationDragIndicator(.visible)
        .onAppear { isFocused = true }
    }

    private func commit() {
        let trimmed = written.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        onSave(trimmed, replaceAll, always)
        dismiss()
    }
}

private struct TakeSummarySheet: View {
    let summary: MeetingSummary
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    if !summary.overview.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            heading("Overview")
                            Text(summary.overview)
                                .typeset(Bauspiel.Typography.words)
                                .foregroundStyle(Bauspiel.Palette.ink)
                                .textSelection(.enabled)
                                .inItsOwnDirection(summary.overview)
                        }
                    }
                    bulletSection("Decisions", items: summary.decisions)
                    bulletSection("Action items", items: summary.actionItems)
                    bulletSection("Open questions", items: summary.openQuestions)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, TakeView.margin)
                .padding(.vertical, 16)
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Text("Summary")
                        .typeset(Bauspiel.Typography.label)
                        .foregroundStyle(Bauspiel.Palette.ink)
                        .accessibilityAddTraits(.isHeader)
                }
                ToolbarItem(placement: .bottomBar) {
                    Button {
                        Clipboard.copy(summary.markdown)
                        copied = true
                        Task {
                            try? await Task.sleep(for: .seconds(Bauspiel.Motion.Seconds.copiedHold))
                            copied = false
                        }
                    } label: {
                        Label {
                            Text(copied ? "Copied" : "Copy")
                        } icon: {
                            if copied {
                                Sign.done.image(size: 20).renderingMode(.original)
                            } else {
                                Tool.image("il-copy")
                            }
                        }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 12) {
                        Button {
                            ShareSheetPresenter.shareSmartText(summary.markdown)
                        } label: {
                            Label { Text("Share") } icon: { Tool.image("il-share") }
                        }
                        Button { dismiss() } label: { Label("Done", image: "il-check") }
                    }
                }
            }
        }
        .tint(Bauspiel.Palette.ink)
        .presentationDetents([.medium, .large])
    }

    private func heading(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .typeset(Bauspiel.Typography.smallLabel)
            .foregroundStyle(Bauspiel.Palette.grey)
            .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder
    private func bulletSection(_ title: LocalizedStringKey, items: [String]) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                heading(title)
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        RoundedRectangle(cornerRadius: Bauspiel.Radius.small, style: .continuous)
                            .fill(Bauspiel.Palette.ink)
                            .frame(width: 6, height: 6)
                            .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 5 }
                            .accessibilityHidden(true)
                        Text(item)
                            .typeset(Bauspiel.Typography.body)
                            .foregroundStyle(Bauspiel.Palette.ink)
                            .textSelection(.enabled)
                    }
                    .inItsOwnDirection(item)
                }
            }
        }
    }
}
