import DictationCore
import SwiftUI

// Every picture in onboarding is built from the family's own blocks and signs,
// and from leading and trailing edges only, so the whole set mirrors for a
// language written from the right without a second drawing.

// MARK: - Step 1: the gesture, playing by itself

/// The whole product in one loop: the key goes down, the voice sign listens,
/// the dots write, and clean words land in a note. Nobody has to press
/// anything to understand what the app is for. Pressing the real key pushes
/// the drawn one down, so the first touch already answers.
struct WelcomeDemoStage: View {
    let hotkeyTitle: String
    let hotkeyShortTitle: String
    let isKeyDown: Bool
    let wasPressed: Bool

    enum Phase: Equatable {
        case rest, listening, writing, done
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase: Phase = .rest
    @State private var heardWords = 0

    private var spokenWords: [String] { OnboardingDemo.spoken().split(separator: " ").map(String.init) }

    /// Reduce Motion shows where the loop ends: everything said, everything typed.
    private var shown: Phase { reduceMotion ? .done : phase }

    var body: some View {
        VStack(spacing: 14) {
            note
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(
                    L10n.tr("You say") + ": " + OnboardingDemo.spoken() + " "
                        + L10n.tr("It types") + ": " + OnboardingDemo.typed()
                )

            capsule
                .accessibilityHidden(true)

            KeyCap(title: hotkeyShortTitle, size: .hero, isPressed: isKeyDown || shown == .listening)

            HStack(spacing: 6) {
                if wasPressed {
                    SignView(sign: .done, size: 16)
                        .transition(.scale(scale: Bauspiel.Motion.doneScale).combined(with: .opacity))
                }
                Text(wasPressed ? L10n.tr("That is your dictation key.") : L10n.tr("Press %@ to test your key.", hotkeyTitle))
                    .bauspiel(Bauspiel.Typography.body)
                    .foregroundStyle(wasPressed ? Bauspiel.Palette.ink : Bauspiel.Palette.grey)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(minHeight: 20)
            .animation(reduceMotion ? nil : Bauspiel.Motion.doneIn, value: wasPressed)
        }
        .task(id: reduceMotion) {
            guard !reduceMotion else { return }
            await play()
        }
    }

    /// The note the words land in: what was said above, what was typed below.
    private var note: some View {
        VStack(alignment: .leading, spacing: 0) {
            line(
                label: L10n.tr("You say"),
                full: OnboardingDemo.spoken(),
                visible: spokenSoFar,
                role: Bauspiel.Typography.wordsSmall,
                colour: Bauspiel.Palette.grey
            )
            .padding(.horizontal, 18)
            .padding(.top, 14)
            .padding(.bottom, 12)

            BlockDivider(inset: 0)

            line(
                label: L10n.tr("It types"),
                full: OnboardingDemo.typed(),
                visible: shown == .done ? OnboardingDemo.typed() : "",
                role: Bauspiel.Typography.words,
                colour: Bauspiel.Palette.ink
            )
            .padding(.horizontal, 18)
            .padding(.top, 12)
            .padding(.bottom, 14)
        }
        .frame(maxWidth: 520, alignment: .leading)
        .contentBlock(padding: 0)
        .animation(reduceMotion ? nil : Bauspiel.Motion.doneIn, value: shown)
    }

    /// One line of the note. The whole sentence holds its room from the start,
    /// so nothing below it moves while the words arrive.
    private func line(
        label: String,
        full: String,
        visible: String,
        role: Bauspiel.Typography.Role,
        colour: Color
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            LabelText(label, role: Bauspiel.Typography.smallLabel)
                .foregroundStyle(Bauspiel.Palette.grey)
            Text(full)
                .bauspiel(role)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .hidden()
                .overlay(alignment: .topLeading) {
                    Text(visible)
                        .bauspiel(role)
                        .foregroundStyle(colour)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
        }
    }

    private var spokenSoFar: String {
        switch shown {
        case .rest: return ""
        case .listening: return spokenWords.prefix(heardWords).joined(separator: " ")
        case .writing, .done: return OnboardingDemo.spoken()
        }
    }

    private var capsule: some View {
        HStack(spacing: 10) {
            switch shown {
            case .rest:
                SkylineSign(levels: Skyline.rest, colour: Bauspiel.Palette.soft3, rests: true)
                    .scaleEffect(0.75)
                    .frame(width: 28, height: 18)
                LabelText(L10n.tr("Ready"), role: Bauspiel.Typography.smallLabel)
                    .foregroundStyle(Bauspiel.Palette.grey)
            case .listening:
                LiveDemoSkyline(active: true, color: Bauspiel.Palette.red)
                LabelText(L10n.tr("Listening"), role: Bauspiel.Typography.smallLabel)
                    .foregroundStyle(Bauspiel.Palette.ink)
            case .writing:
                WritingDots(dot: 6)
                LabelText(L10n.mac("Writing"), role: Bauspiel.Typography.smallLabel)
                    .foregroundStyle(Bauspiel.Palette.ink)
            case .done:
                SignView(sign: .done, size: 16)
                    .transition(.scale(scale: Bauspiel.Motion.doneScale).combined(with: .opacity))
                LabelText(L10n.mac("Pasted"), role: Bauspiel.Typography.smallLabel)
                    .foregroundStyle(Bauspiel.Palette.ink)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 32)
        .glassBlock(.capsule)
        .animation(reduceMotion ? nil : Bauspiel.Motion.slide, value: shown)
    }

    /// Rest, listen while the words arrive, write, land, and again.
    private func play() async {
        let pause: (Double) async -> Bool = { seconds in
            (try? await Task.sleep(for: .seconds(seconds))) != nil
        }
        while !Task.isCancelled {
            phase = .rest
            heardWords = 0
            guard await pause(1.1) else { return }
            phase = .listening
            for count in 1...max(1, spokenWords.count) {
                heardWords = count
                guard await pause(0.26) else { return }
            }
            guard await pause(0.3) else { return }
            phase = .writing
            guard await pause(0.9) else { return }
            phase = .done
            guard await pause(3.2) else { return }
        }
    }
}

/// Gentle animated Bauspiel skyline for interactive onboarding previews.
/// Honors Reduce Motion with a calm static waveform.
struct LiveDemoSkyline: View {
    let active: Bool
    let color: Color
    var scale: CGFloat = 0.72

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if reduceMotion || !active {
            SkylineSign(
                levels: active ? [2, 4, 5, 3, 2] : Skyline.rest,
                colour: color,
                rests: !active
            )
            .scaleEffect(scale)
            .frame(width: 40 * scale, height: 24 * scale)
        } else {
            TimelineView(.animation(minimumInterval: 0.14)) { timeline in
                let t = timeline.date.timeIntervalSinceReferenceDate
                let levels = (0..<5).map { col -> Int in
                    let wave = 0.5 + 0.5 * sin(t * 5.2 + Double(col) * 1.15)
                    return min(5, max(1, 1 + Int((wave * 4).rounded())))
                }
                SkylineSign(levels: levels, colour: color)
                    .scaleEffect(scale)
                    .frame(width: 40 * scale, height: 24 * scale)
            }
        }
    }
}

// MARK: - Step 2: what the Mac is about to show

/// The question macOS asks about the microphone, drawn before it appears, with
/// the answer marked. A person who has seen the picture recognises the real
/// thing and is not startled by it.
struct MicrophoneAlertPicture: View {
    /// The question in macOS's own words, so the picture and the real thing agree.
    let question: MicrophoneQuestion

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var beat = false

    var body: some View {
        VStack(spacing: 12) {
            BrandMarkGlyph(size: 30)

            Text(question.question)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Bauspiel.Palette.ink)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                answer(question.deny, chosen: false)
                answer(question.allow, chosen: true)
            }
        }
        .padding(18)
        .frame(width: 300)
        .background(Bauspiel.Palette.page, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.pane, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Bauspiel.Radius.pane, style: .continuous)
                .strokeBorder(Bauspiel.Palette.soft3, lineWidth: 1)
        }
        // The answers sit where macOS will put them, not where this window would.
        .environment(\.layoutDirection, question.isRightToLeft ? .rightToLeft : .leftToRight)
        .padding(16)
        .frame(maxWidth: .infinity)
        .contentBlock(padding: 0)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.tr("macOS will ask once. Choose “%@”.", question.allow))
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: Bauspiel.Motion.Seconds.dotsPulse).repeatForever(autoreverses: true)) {
                beat = true
            }
        }
    }

    private func answer(_ title: String, chosen: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: Bauspiel.Radius.large, style: .continuous)
        return Text(title)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(Bauspiel.Palette.ink)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, minHeight: 28)
            .background(Bauspiel.Palette.soft, in: shape)
            .overlay {
                if chosen {
                    shape.strokeBorder(Bauspiel.Palette.ink, lineWidth: 2)
                        .padding(-4)
                        .opacity(beat ? 1 : Bauspiel.Motion.pulseLow)
                }
            }
    }
}

/// The list in System Settings with OpenRamble's row in it and its switch
/// going on: the one thing to do there, shown before the person gets there.
struct SettingsSwitchPicture: View {
    /// Already on: the switch rests there instead of showing how.
    let isOn: Bool
    /// The same instruction in words, for VoiceOver.
    let spoken: String

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false

    var body: some View {
        VStack(spacing: 0) {
            placeholderRow(width: 92)
            BlockDivider(inset: 12)
            HStack(spacing: 10) {
                BrandMarkGlyph(size: 20)
                Text("OpenRamble")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Bauspiel.Palette.ink)
                Spacer(minLength: 8)
                MiniSwitch(isOn: isOn || shown)
            }
            .padding(.horizontal, 12)
            .frame(height: 40)
            BlockDivider(inset: 12)
            placeholderRow(width: 64)
        }
        .background(Bauspiel.Palette.page, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.pane, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Bauspiel.Radius.pane, style: .continuous)
                .strokeBorder(Bauspiel.Palette.soft3, lineWidth: 1)
        }
        // System Settings speaks the Mac's language, so its switch is on the
        // side the Mac puts it, not the side this window would.
        .environment(\.layoutDirection, MicrophoneQuestion.current().isRightToLeft ? .rightToLeft : .leftToRight)
        .padding(16)
        .contentBlock(padding: 0)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
        .task(id: isOn || reduceMotion) {
            guard !isOn, !reduceMotion else {
                shown = true
                return
            }
            while !Task.isCancelled {
                shown = false
                guard (try? await Task.sleep(for: .seconds(1.1))) != nil else { return }
                shown = true
                guard (try? await Task.sleep(for: .seconds(1.9))) != nil else { return }
            }
        }
    }

    private func placeholderRow(width: CGFloat) -> some View {
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous)
                .fill(Bauspiel.Palette.soft)
                .frame(width: 20, height: 20)
            RoundedRectangle(cornerRadius: Bauspiel.Radius.small, style: .continuous)
                .fill(Bauspiel.Palette.soft)
                .frame(width: width, height: 8)
            Spacer(minLength: 8)
            MiniSwitch(isOn: false)
                .opacity(0.5)
        }
        .padding(.horizontal, 12)
        .frame(height: 36)
        .accessibilityHidden(true)
    }
}

/// The family's switch, drawn only: a block that slides in a slot.
private struct MiniSwitch: View {
    let isOn: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let width: CGFloat = 32, height: CGFloat = 20, inset: CGFloat = 3
        let side = height - 2 * inset
        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous)
                .fill(isOn ? Bauspiel.Palette.ink : Bauspiel.Palette.soft)
            RoundedRectangle(cornerRadius: Bauspiel.Radius.small, style: .continuous)
                .fill(isOn ? Bauspiel.Palette.onInk : Bauspiel.Palette.grey)
                .frame(width: side, height: side)
                .offset(x: isOn ? width - inset - side : inset)
        }
        .frame(width: width, height: height)
        .animation(reduceMotion ? nil : Bauspiel.Motion.move, value: isOn)
        .accessibilityHidden(true)
    }
}

// MARK: - Step 4: one picture for each thing the app does

/// The picture that goes with a tour topic.
struct OnboardingTourScene: View {
    let topic: OnboardingTourTopic
    let keys: OnboardingTourKeys
    let callDetectionEnabled: Bool

    var body: some View {
        Group {
            switch topic {
            case .cleanUp: CleanUpScene()
            case .handsFree: HandsFreeScene(key: keys.dictationKeyCap)
            case .words: WordsScene()
            case .languages: LanguagesScene()
            case .editByVoice: EditByVoiceScene(shortcut: keys.editSelection)
            case .calls: MeetingsPreviewCanvas(callDetectionEnabled: callDetectionEnabled)
            case .screen: ScreenRecordingPreviewCanvas()
            case .files: FileImportPreviewCanvas()
            case .history: HistoryScene(lastTake: keys.lastTake)
            case .developers: TerminalScene()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// A scene's frame: one soft block, its content centred.
private struct SceneBlock<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(18)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentBlock(padding: 0)
    }
}

/// A white card inside a scene.
private struct SceneCard<Content: View>: View {
    var alignment: HorizontalAlignment = .leading
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: alignment, spacing: 6) { content }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: alignment == .leading ? .leading : .center)
            .background(Bauspiel.Palette.page, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous))
    }
}

/// Said messy above, typed clean below.
private struct CleanUpScene: View {
    var body: some View {
        SceneBlock {
            VStack(spacing: 10) {
                SceneCard {
                    LabelText(L10n.tr("You say"), role: Bauspiel.Typography.smallLabel)
                        .foregroundStyle(Bauspiel.Palette.grey)
                    Text(OnboardingDemo.spoken())
                        .bauspiel(Bauspiel.Typography.wordsSmall)
                        .foregroundStyle(Bauspiel.Palette.grey)
                        .fixedSize(horizontal: false, vertical: true)
                }
                SignView(sign: .dots, size: 16)
                SceneCard {
                    LabelText(L10n.tr("It types"), role: Bauspiel.Typography.smallLabel)
                        .foregroundStyle(Bauspiel.Palette.grey)
                    Text(OnboardingDemo.typed())
                        .bauspiel(Bauspiel.Typography.words)
                        .foregroundStyle(Bauspiel.Palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// The key twice, then a running take with nothing held.
private struct HandsFreeScene: View {
    let key: String

    var body: some View {
        SceneBlock {
            VStack(spacing: 18) {
                HStack(spacing: 10) {
                    LiveDemoSkyline(active: true, color: Bauspiel.Palette.red)
                    Text("0:42")
                        .bauspiel(Bauspiel.Typography.timer)
                        .foregroundStyle(Bauspiel.Palette.ink)
                    KeyCap(title: key)
                }
                .padding(.horizontal, 14)
                .frame(height: 36)
                .glassBlock(.capsule)

                HStack(spacing: 8) {
                    KeyCap(title: key, size: .large)
                    Text("× 2")
                        .bauspiel(Bauspiel.Typography.title)
                        .foregroundStyle(Bauspiel.Palette.ink)
                }
            }
        }
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityHidden(true)
    }
}

/// A name spelled right, and a short phrase that becomes a long one.
private struct WordsScene: View {
    var body: some View {
        SceneBlock {
            VStack(spacing: 10) {
                pair(heard: "open ramble", written: "OpenRamble")
                pair(heard: L10n.tr("my email"), written: "anna@example.com")
            }
        }
        .accessibilityHidden(true)
    }

    private func pair(heard: String, written: String) -> some View {
        SceneCard {
            HStack(spacing: 10) {
                Text(heard)
                    .bauspiel(Bauspiel.Typography.wordsSmall)
                    .foregroundStyle(Bauspiel.Palette.grey)
                    .fixedSize(horizontal: false, vertical: true)
                ToolIcon(symbol: "arrow.right", size: 14)
                    .foregroundStyle(Bauspiel.Palette.grey)
                    .flipsForRightToLeftLayoutDirection(true)
                Text(written)
                    .bauspiel(Bauspiel.Typography.wordsSmall)
                    .fontWeight(.semibold)
                    .foregroundStyle(Bauspiel.Palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
        }
    }
}

/// The same greeting in the languages the model understands. Nothing here is
/// translated: each word is already in its own language.
private struct LanguagesScene: View {
    private static let greetings = [
        "Hello", "Привет", "Γεια σου", "Bonjour", "Hola", "Hallo", "Ciao", "Cześć",
        "Olá", "Привіт", "Hej", "Ahoj", "Здравей", "Bună", "Szia", "Tere", "Moi",
        "Sveiki", "Labas", "Bok", "Živjo", "Bongu", "שלום",
    ]

    var body: some View {
        SceneBlock {
            FlowRows(spacing: 8) {
                ForEach(Self.greetings, id: \.self) { word in
                    Text(word)
                        .bauspiel(Bauspiel.Typography.wordsSmall)
                        .foregroundStyle(Bauspiel.Palette.ink)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Bauspiel.Palette.page, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous))
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// Words in rows, wrapping like text, centred.
private struct FlowRows: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(subviews, width: proposal.width ?? .infinity)
        let height = rows.reduce(CGFloat(0)) { $0 + $1.height } + spacing * CGFloat(max(0, rows.count - 1))
        return CGSize(width: proposal.width ?? rows.map(\.width).max() ?? 0, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(subviews, width: bounds.width) {
            var x = bounds.minX + (bounds.width - row.width) / 2
            for index in row.items {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(
                    at: CGPoint(x: x, y: y + (row.height - size.height) / 2),
                    proposal: ProposedViewSize(size)
                )
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row {
        var items: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> [Row] {
        var rows: [Row] = [Row()]
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let needed = rows[rows.count - 1].items.isEmpty ? size.width : rows[rows.count - 1].width + spacing + size.width
            if needed > width, !rows[rows.count - 1].items.isEmpty {
                rows.append(Row())
            }
            let last = rows.count - 1
            rows[last].width = rows[last].items.isEmpty ? size.width : rows[last].width + spacing + size.width
            rows[last].height = max(rows[last].height, size.height)
            rows[last].items.append(index)
        }
        return rows
    }
}

/// Selected text, the shortcut, and what to say to it.
private struct EditByVoiceScene: View {
    let shortcut: String

    var body: some View {
        SceneBlock {
            VStack(spacing: 14) {
                SceneCard {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach([1.0, 0.86, 0.6], id: \.self) { part in
                            GeometryReader { proxy in
                                RoundedRectangle(cornerRadius: Bauspiel.Radius.small, style: .continuous)
                                    .fill(Bauspiel.Palette.blue.opacity(0.28))
                                    .frame(width: proxy.size.width * part)
                            }
                            .frame(height: 10)
                        }
                    }
                }
                HStack(spacing: 10) {
                    KeyCap(title: shortcut, size: .large)
                    HStack(spacing: 8) {
                        LiveDemoSkyline(active: true, color: Bauspiel.Palette.red, scale: 0.6)
                        Text(L10n.tr("“Make it shorter.”"))
                            .bauspiel(Bauspiel.Typography.wordsSmall)
                            .foregroundStyle(Bauspiel.Palette.ink)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .glassBlock(.capsule)
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// Miniature of the meeting recorder: the two sides of a call, written down
/// with who said what, and the quiet pill that offers to record.
struct MeetingsPreviewCanvas: View {
    let callDetectionEnabled: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                SignView(sign: .rec, size: 13)
                Text("14:22")
                    .bauspiel(Bauspiel.Typography.timer)
                    .foregroundStyle(Bauspiel.Palette.ink)
                    .fixedSize()
                Spacer(minLength: 4)
                HStack(spacing: 5) {
                    Text(L10n.tr("You"))
                        .bauspiel(Bauspiel.Typography.meta)
                        .foregroundStyle(Bauspiel.Palette.grey)
                        .fixedSize()
                    miniLevelBars(heights: [4, 9, 12, 7, 5], color: Bauspiel.Palette.red)
                }
                HStack(spacing: 5) {
                    Text(L10n.tr("Others"))
                        .bauspiel(Bauspiel.Typography.meta)
                        .foregroundStyle(Bauspiel.Palette.grey)
                        .fixedSize()
                    miniLevelBars(heights: [3, 6, 10, 8, 4], color: Bauspiel.Palette.ink)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Bauspiel.Palette.page, in: Capsule(style: .continuous))

            VStack(alignment: .leading, spacing: 9) {
                speakerTurn(
                    speaker: L10n.tr("You"),
                    time: "00:12",
                    line: L10n.tr("Let’s keep the release small and ship today.")
                )
                BlockDivider(inset: 0)
                speakerTurn(
                    speaker: L10n.tr("Alex"),
                    time: "00:18",
                    line: L10n.tr("Sounds good, I’ll verify the update feed.")
                )
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Bauspiel.Palette.page, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous))

            Spacer(minLength: 0)

            HStack(spacing: 8) {
                ToolIcon(symbol: "person.2", size: 14)
                    .foregroundStyle(callDetectionEnabled ? Bauspiel.Palette.ink : Bauspiel.Palette.grey)
                Text(L10n.tr("%@ call detected", "Zoom"))
                    .bauspiel(Bauspiel.Typography.note)
                    .foregroundStyle(callDetectionEnabled ? Bauspiel.Palette.ink : Bauspiel.Palette.grey)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                SignView(sign: .rec, size: 14, ink: callDetectionEnabled ? nil : Bauspiel.Palette.soft3)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Bauspiel.Palette.page, in: Capsule(style: .continuous))
            .overlay {
                if callDetectionEnabled {
                    Capsule(style: .continuous).strokeBorder(Bauspiel.Palette.ink, lineWidth: 1.5)
                }
            }
            .animation(reduceMotion ? nil : Bauspiel.Motion.quick, value: callDetectionEnabled)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .contentBlock(padding: 0)
        .accessibilityHidden(true)
    }

    private func speakerTurn(speaker: String, time: String, line: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                LabelText(speaker, role: Bauspiel.Typography.smallLabel)
                    .foregroundStyle(Bauspiel.Palette.ink)
                Text(time)
                    .bauspiel(Bauspiel.Typography.meta)
                    .foregroundStyle(Bauspiel.Palette.grey)
            }
            Text(line)
                .bauspiel(Bauspiel.Typography.note)
                .foregroundStyle(Bauspiel.Palette.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func miniLevelBars(heights: [CGFloat], color: Color) -> some View {
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(Array(heights.enumerated()), id: \.offset) { _, h in
                RoundedRectangle(cornerRadius: 1, style: .continuous)
                    .fill(color)
                    .frame(width: 2.5, height: h)
            }
        }
        .frame(height: 12, alignment: .bottom)
    }
}

/// Miniature display with the camera in a corner and the stop bar under it.
/// Clicking the camera moves it, as it does on the real screen.
struct ScreenRecordingPreviewCanvas: View {
    @State private var bubbleCorner: BubbleCorner = .bottomLeading
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    enum BubbleCorner: CaseIterable {
        case topLeading, topTrailing, bottomLeading, bottomTrailing

        var alignment: Alignment {
            switch self {
            case .topLeading: return .topLeading
            case .topTrailing: return .topTrailing
            case .bottomLeading: return .bottomLeading
            case .bottomTrailing: return .bottomTrailing
            }
        }

        var next: BubbleCorner {
            switch self {
            case .bottomLeading: return .bottomTrailing
            case .bottomTrailing: return .topTrailing
            case .topTrailing: return .topLeading
            case .topLeading: return .bottomLeading
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack(alignment: bubbleCorner.alignment) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 5) {
                        ForEach(0..<3, id: \.self) { _ in
                            Circle()
                                .fill(Bauspiel.Palette.soft3)
                                .frame(width: 6, height: 6)
                        }
                        Spacer()
                    }
                    RoundedRectangle(cornerRadius: Bauspiel.Radius.small)
                        .fill(Bauspiel.Palette.soft)
                        .frame(width: 110, height: 8)
                    RoundedRectangle(cornerRadius: Bauspiel.Radius.small)
                        .fill(Bauspiel.Palette.soft)
                        .frame(maxWidth: .infinity)
                        .frame(height: 6)
                    RoundedRectangle(cornerRadius: Bauspiel.Radius.small)
                        .fill(Bauspiel.Palette.soft)
                        .frame(width: 150, height: 6)
                    Spacer(minLength: 0)
                }
                .padding(12)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(Bauspiel.Palette.page, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous))
                .accessibilityHidden(true)

                Button {
                    withAnimation(reduceMotion ? nil : Bauspiel.Motion.move) {
                        bubbleCorner = bubbleCorner.next
                    }
                } label: {
                    ZStack {
                        Circle()
                            .fill(Bauspiel.Palette.soft)
                            .frame(width: 44, height: 44)
                        Circle()
                            .strokeBorder(Bauspiel.Palette.ink, lineWidth: 1.5)
                            .frame(width: 44, height: 44)
                        ToolIcon(symbol: "video", size: 16)
                            .foregroundStyle(Bauspiel.Palette.ink)
                    }
                }
                .buttonStyle(.plain)
                .padding(10)
                .help(L10n.tr("Click to move the camera bubble"))
                .accessibilityLabel(L10n.tr("Move camera bubble preview"))
            }

            HStack(spacing: 8) {
                SignView(sign: .rec, size: 12)
                Text("01:24")
                    .bauspiel(Bauspiel.Typography.timer)
                    .foregroundStyle(Bauspiel.Palette.ink)
                Spacer(minLength: 4)
                ToolIcon(symbol: "pause.fill", size: 12)
                    .foregroundStyle(Bauspiel.Palette.ink)
                SignView(sign: .stop, size: 12)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Bauspiel.Palette.page, in: Capsule(style: .continuous))
            .accessibilityHidden(true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .contentBlock(padding: 0)
    }
}

/// A file dropped in, a transcript out, a word clicked to hear its moment.
struct FileImportPreviewCanvas: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(spacing: 8) {
                ToolIcon(symbol: "square.and.arrow.down", size: 18)
                    .foregroundStyle(Bauspiel.Palette.ink)
                    .frame(width: 34, height: 34)
                    .background(Bauspiel.Palette.soft, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous))

                LabelText(L10n.tr("Drop to transcribe"), role: Bauspiel.Typography.label)
                    .foregroundStyle(Bauspiel.Palette.ink)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 5) {
                    ForEach(["M4A", "MP3", "WAV", "MP4", "MOV"], id: \.self) { ext in
                        Text(ext)
                            .bauspiel(Bauspiel.Typography.meta)
                            .foregroundStyle(Bauspiel.Palette.grey)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Bauspiel.Palette.soft, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.small, style: .continuous))
                    }
                }
                .environment(\.layoutDirection, .leftToRight)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.vertical, 14)
            .padding(.horizontal, 10)
            .background(Bauspiel.Palette.page, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous)
                    .strokeBorder(Bauspiel.Palette.edge, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
            }

            HStack(spacing: 8) {
                ToolIcon(symbol: "play.fill", size: 12)
                    .foregroundStyle(Bauspiel.Palette.ink)
                Text("00:42")
                    .bauspiel(Bauspiel.Typography.meta)
                    .foregroundStyle(Bauspiel.Palette.grey)
                wordBars
                Spacer(minLength: 0)
            }
            .padding(11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Bauspiel.Palette.page, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous))
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .contentBlock(padding: 0)
        .accessibilityHidden(true)
    }

    /// A line of words as bars, one of them picked out: the word being heard.
    private var wordBars: some View {
        HStack(spacing: 4) {
            ForEach(Array([22, 34, 16, 40, 26, 30].enumerated()), id: \.offset) { index, width in
                RoundedRectangle(cornerRadius: Bauspiel.Radius.small, style: .continuous)
                    .fill(index == 3 ? Bauspiel.Palette.ink : Bauspiel.Palette.soft3)
                    .frame(width: CGFloat(width), height: 8)
            }
        }
    }
}

/// A search, and what it found: dictations, a call, a screen recording.
private struct HistoryScene: View {
    let lastTake: String

    var body: some View {
        SceneBlock {
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    ToolIcon(symbol: "magnifyingglass", size: 14)
                        .foregroundStyle(Bauspiel.Palette.grey)
                    RoundedRectangle(cornerRadius: Bauspiel.Radius.small, style: .continuous)
                        .fill(Bauspiel.Palette.soft3)
                        .frame(width: 70, height: 8)
                    Spacer(minLength: 0)
                    KeyCap(title: "⌘K")
                }
                .padding(.horizontal, 12)
                .frame(height: 36)
                .background(Bauspiel.Palette.page, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous)
                        .strokeBorder(Bauspiel.Palette.ink, lineWidth: Bauspiel.Line.field)
                }

                row(symbol: "mic", widths: [120, 60])
                row(symbol: "person.2", widths: [90, 110])
                row(symbol: "display", widths: [140, 40])

                HStack(spacing: 8) {
                    Spacer(minLength: 0)
                    ToolIcon(symbol: "doc.on.clipboard", size: 14)
                        .foregroundStyle(Bauspiel.Palette.grey)
                    KeyCap(title: lastTake)
                }
                .padding(.top, 4)
            }
        }
        .accessibilityHidden(true)
    }

    private func row(symbol: String, widths: [CGFloat]) -> some View {
        HStack(spacing: 10) {
            ToolIcon(symbol: symbol, size: 14)
                .foregroundStyle(Bauspiel.Palette.ink)
            ForEach(widths, id: \.self) { width in
                RoundedRectangle(cornerRadius: Bauspiel.Radius.small, style: .continuous)
                    .fill(Bauspiel.Palette.soft3)
                    .frame(width: width, height: 8)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .frame(height: 32)
        .background(Bauspiel.Palette.page, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous))
    }
}

/// A terminal line, dictated. Where spoken commands exist, it also runs when
/// you say so.
private struct TerminalScene: View {
    var body: some View {
        SceneBlock {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 5) {
                        ForEach(0..<3, id: \.self) { _ in
                            Circle().fill(Bauspiel.Palette.soft3).frame(width: 6, height: 6)
                        }
                    }
                    HStack(spacing: 8) {
                        Text("$")
                            .font(.system(size: 13, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Bauspiel.Palette.grey)
                        Text("git status")
                            .font(.system(size: 13, weight: .regular, design: .monospaced))
                            .foregroundStyle(Bauspiel.Palette.ink)
                        Spacer(minLength: 0)
                        if OnboardingDemo.cleansUp() {
                            KeyCap(title: "↩")
                        }
                    }
                }
                .padding(12)
                .background(Bauspiel.Palette.page, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous))
                .environment(\.layoutDirection, .leftToRight)

                HStack(spacing: 8) {
                    LiveDemoSkyline(active: true, color: Bauspiel.Palette.red, scale: 0.6)
                    Text(OnboardingDemo.cleansUp() ? L10n.tr("“Git status. Send it.”") : "“Git status.”")
                        .bauspiel(Bauspiel.Typography.wordsSmall)
                        .foregroundStyle(Bauspiel.Palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .glassBlock(.capsule)
            }
        }
        .accessibilityHidden(true)
    }
}

/// One push that connects the AI apps on this Mac to the person's recordings,
/// and says so when it is done.
struct OnboardingAIConnectButton: View {
    @State private var snapshot: AIWorkflowBridge.BridgeSnapshot
    @State private var isWorking = false
    @State private var errorMessage: String?
    private let refreshOnAppear: Bool

    init(
        snapshot: AIWorkflowBridge.BridgeSnapshot = AIWorkflowBridge.inspect(),
        refreshOnAppear: Bool = true
    ) {
        _snapshot = State(initialValue: snapshot)
        self.refreshOnAppear = refreshOnAppear
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                connect()
            } label: {
                if isWorking {
                    WritingDots()
                } else {
                    ToolLabel(
                        snapshot.isConnected ? L10n.tr("Connected") : L10n.tr("Set Up Automatically"),
                        symbol: snapshot.isConnected ? nil : "sparkles",
                        done: snapshot.isConnected
                    )
                }
            }
            .buttonStyle(SoftButtonStyle())
            .disabled(isWorking || snapshot.isConnected)

            if let errorMessage {
                Text(errorMessage)
                    .bauspiel(Bauspiel.Typography.note)
                    .foregroundStyle(Bauspiel.Palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onAppear {
            if refreshOnAppear {
                snapshot = AIWorkflowBridge.inspect()
            }
        }
    }

    private func connect() {
        isWorking = true
        errorMessage = nil
        Task.detached(priority: .userInitiated) {
            do {
                let updated = try AIWorkflowBridge.connectAll()
                await MainActor.run {
                    snapshot = updated
                    isWorking = false
                }
            } catch {
                await MainActor.run {
                    isWorking = false
                    errorMessage = error.localizedDescription
                }
            }
        }
    }
}

// MARK: - Step 5: where it lives, and what its signs mean

/// The strip at the top of the screen with OpenRamble's mark picked out: the
/// place to look once this window is closed. Its ends follow the language, as
/// the real menu bar does.
struct MenuBarHomePicture: View {
    var body: some View {
        HStack(spacing: 14) {
            ForEach([34, 26, 40], id: \.self) { width in
                RoundedRectangle(cornerRadius: Bauspiel.Radius.small, style: .continuous)
                    .fill(Bauspiel.Palette.soft3)
                    .frame(width: CGFloat(width), height: 7)
            }
            Spacer(minLength: 12)
            BrandMarkGlyph(size: 16)
                .padding(5)
                .overlay {
                    RoundedRectangle(cornerRadius: Bauspiel.Radius.large, style: .continuous)
                        .strokeBorder(Bauspiel.Palette.ink, lineWidth: 2)
                }
            ForEach([12, 16], id: \.self) { width in
                RoundedRectangle(cornerRadius: Bauspiel.Radius.small, style: .continuous)
                    .fill(Bauspiel.Palette.soft3)
                    .frame(width: CGFloat(width), height: 9)
            }
            Text("09:41")
                .bauspiel(Bauspiel.Typography.meta)
                .foregroundStyle(Bauspiel.Palette.grey)
        }
        .padding(.horizontal, 16)
        .frame(height: 40)
        .background(Bauspiel.Palette.page, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.large, style: .continuous))
        .padding(12)
        .contentBlock(padding: 0)
        .accessibilityHidden(true)
    }
}

/// The four signs the app ever shows, and what each one means. One colour,
/// one meaning: learn them here and nothing on screen needs reading again.
struct SignsLegend: View {
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            sign(.sky, L10n.tr("Listening"), L10n.tr("It hears you."))
            sign(.dots, L10n.mac("Writing"), L10n.tr("Your speech is becoming text."))
            sign(.done, L10n.tr("Done"), L10n.tr("The words are in place."))
            sign(.need, L10n.tr("Needs you"), L10n.tr("Something is waiting for you."))
        }
    }

    private func sign(_ sign: Sign, _ title: String, _ meaning: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SignView(sign: sign, size: 24)
            LabelText(title)
                .foregroundStyle(Bauspiel.Palette.ink)
                .fixedSize(horizontal: false, vertical: true)
            Text(meaning)
                .bauspiel(Bauspiel.Typography.note)
                .foregroundStyle(Bauspiel.Palette.grey)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .contentBlock(padding: 14)
        .accessibilityElement(children: .combine)
    }
}
