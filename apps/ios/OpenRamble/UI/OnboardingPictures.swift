import DictationCore
import SwiftUI

// The pictures of the first run: what a take looks like, what iOS is about to
// ask, where the switches are in Settings, and one scene for each thing the
// tour shows. They are drawings, not controls; VoiceOver reads each one as the
// sentence it stands for.

private typealias Palette = Bauspiel.Palette

// MARK: - The demo on the first screen

/// A take, playing by itself: the block pressed, the words heard, written, done.
struct WelcomeDemoStage: View {
    enum Phase: Equatable { case rest, listening, writing, done }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase: Phase = .rest
    @State private var heardWords = 0

    private var spokenWords: [String] { IOSOnboardingDemo.spoken().split(separator: " ").map(String.init) }
    /// Reduce Motion shows where the loop ends: everything said, everything typed.
    private var shown: Phase { reduceMotion ? .done : phase }

    var body: some View {
        VStack(spacing: 16) {
            DemoNote(
                spoken: spokenSoFar,
                spokenFull: IOSOnboardingDemo.spoken(),
                typed: shown == .done ? IOSOnboardingDemo.typed() : "",
                typedFull: IOSOnboardingDemo.typed()
            )
            .animation(reduceMotion ? nil : Bauspiel.Motion.doneIn, value: shown)

            HStack(spacing: 12) {
                DrawnRecordBlock(recording: shown == .listening, side: 40)
                state
                    .frame(minWidth: 96, alignment: .leading)
            }
            .animation(reduceMotion ? nil : Bauspiel.Motion.slide, value: shown)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            String(localized: "you say") + ": " + IOSOnboardingDemo.spoken() + " "
                + String(localized: "it types") + ": " + IOSOnboardingDemo.typed()
        )
        .task(id: reduceMotion) {
            guard !reduceMotion else { return }
            await play()
        }
    }

    /// One word at a time: the old one leaves before the new one arrives,
    /// so two never stand on top of each other.
    private var state: some View {
        ZStack(alignment: .leading) {
            stateWord
                .id(shown)
                .transition(.asymmetric(
                    insertion: .opacity.animation(.easeOut(duration: 0.18).delay(0.1)),
                    removal: .opacity.animation(.easeOut(duration: 0.1))
                ))
        }
        .frame(height: 24)
    }

    @ViewBuilder private var stateWord: some View {
        HStack(spacing: 8) {
            switch shown {
            case .rest:
                Text("tap")
                    .typeset(Bauspiel.Typography.smallLabel)
                    .foregroundStyle(Palette.grey)
            case .listening:
                DemoSkyline(unit: 5)
                Text("listening")
                    .typeset(Bauspiel.Typography.smallLabel)
                    .foregroundStyle(Palette.ink)
            case .writing:
                WritingDots(dot: 4)
                Text("writing")
                    .typeset(Bauspiel.Typography.smallLabel)
                    .foregroundStyle(Palette.ink)
            case .done:
                SignView(sign: .done, size: 16)
                Text("done")
                    .typeset(Bauspiel.Typography.smallLabel)
                    .foregroundStyle(Palette.ink)
            }
        }
    }

    private var spokenSoFar: String {
        switch shown {
        case .rest: return ""
        case .listening: return spokenWords.prefix(heardWords).joined(separator: " ")
        case .writing, .done: return IOSOnboardingDemo.spoken()
        }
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

/// The note the demo's words land in: what was said above, what was typed below.
private struct DemoNote: View {
    let spoken: String
    let spokenFull: String
    let typed: String
    let typedFull: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            line(label: "you say", full: spokenFull, visible: spoken, role: Bauspiel.Typography.wordsSmall, colour: Palette.grey)
                .padding(16)
            Rectangle().fill(Palette.soft3).frame(height: 1)
            line(label: "it types", full: typedFull, visible: typed, role: Bauspiel.Typography.words, colour: Palette.ink)
                .padding(16)
        }
        .background(Palette.soft, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.large, style: .continuous))
    }

    /// The whole sentence holds its room from the start, so nothing below it
    /// moves while the words arrive.
    private func line(
        label: LocalizedStringKey,
        full: String,
        visible: String,
        role: Bauspiel.Typography.Role,
        colour: Color
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .typeset(Bauspiel.Typography.smallLabel)
                .foregroundStyle(Palette.grey)
            Text(full)
                .typeset(role)
                .fixedSize(horizontal: false, vertical: true)
                .hidden()
                .overlay(alignment: .topLeading) {
                    Text(visible)
                        .typeset(role)
                        .foregroundStyle(colour)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .inItsOwnDirection(full)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The red block, drawn: round at rest, square while it listens, as the real
/// one is.
struct DrawnRecordBlock: View {
    let recording: Bool
    var side: CGFloat = 40

    var body: some View {
        let face = recording ? side * 0.86 : side
        let rim = side * 0.07
        let shape = RoundedRectangle(cornerRadius: recording ? side * 0.08 : face / 2, style: .continuous)
        ZStack {
            shape.fill(Palette.redRim).frame(width: face, height: face).offset(y: rim)
            shape.fill(Palette.red).frame(width: face, height: face)
        }
        .frame(width: side, height: side + rim)
        .accessibilityHidden(true)
    }
}

/// The listening sign, moving by itself: a voice without a microphone.
struct DemoSkyline: View {
    var unit: CGFloat = 6
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if reduceMotion {
            columns([2, 4, 5, 3, 2])
        } else {
            TimelineView(.animation(minimumInterval: 0.14)) { timeline in
                let t = timeline.date.timeIntervalSinceReferenceDate
                columns((0..<5).map { column in
                    let wave = 0.5 + 0.5 * sin(t * 5.2 + Double(column) * 1.15)
                    return min(5, max(1, 1 + Int((wave * 4).rounded())))
                })
            }
        }
    }

    private func columns(_ heights: [Int]) -> some View {
        HStack(alignment: .bottom, spacing: unit * 0.28) {
            ForEach(0..<heights.count, id: \.self) { column in
                VStack(spacing: unit * 0.2) {
                    ForEach(0..<heights[column], id: \.self) { _ in
                        RoundedRectangle(cornerRadius: Bauspiel.Radius.small, style: .continuous)
                            .fill(Palette.red)
                            .frame(width: unit, height: unit * 0.55)
                    }
                }
            }
        }
        .frame(height: unit * 4.2, alignment: .bottom)
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityHidden(true)
    }
}

// MARK: - What iOS is about to show

/// The question iOS asks about the microphone, drawn before it appears, with
/// the answer marked. A person who has seen the picture recognises the real
/// thing and is not startled by it.
struct MicrophoneAlertPicture: View {
    let question: MicrophoneQuestion
    /// Why OpenRamble asks, in the words iOS shows under the question.
    let message: String?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var beat = false

    var body: some View {
        VStack(spacing: 8) {
            Text(question.question)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Palette.ink)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if let message {
                Text(message)
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.ink)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 10) {
                answer(question.deny, chosen: false)
                answer(question.allow, chosen: true)
            }
            .padding(.top, 10)
        }
        .padding(20)
        .frame(maxWidth: 300)
        .background(Palette.page, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .strokeBorder(Palette.soft3, lineWidth: 1)
        }
        // The answers sit where iOS will put them, not where this app would.
        .environment(\.layoutDirection, question.isRightToLeft ? .rightToLeft : .leftToRight)
        .padding(16)
        .frame(maxWidth: .infinity)
        .background(Palette.soft, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.large, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "iOS will ask once. Choose “\(question.allow)”."))
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: Bauspiel.Motion.Seconds.dotsPulse).repeatForever(autoreverses: true)) {
                beat = true
            }
        }
    }

    private func answer(_ title: String, chosen: Bool) -> some View {
        let shape = Capsule(style: .continuous)
        return Text(title)
            .font(.system(size: 17, weight: chosen ? .semibold : .regular))
            .foregroundStyle(Palette.ink)
            .multilineTextAlignment(.center)
            .lineLimit(2)
            .minimumScaleFactor(0.8)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(Palette.soft, in: shape)
            .overlay {
                if chosen {
                    shape.strokeBorder(Palette.ink, lineWidth: 2)
                        .padding(-5)
                        .opacity(beat ? 1 : Bauspiel.Motion.pulseLow)
                }
            }
    }
}

/// A page of Settings with OpenRamble's switches in it, going on one after
/// another: the one thing to do there, shown before the person gets there.
struct SettingsSwitchPicture: View {
    /// The rows to turn on, in Settings' own words.
    let rows: [String]
    /// The same instruction in words, for VoiceOver.
    let spoken: String

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var on = 0

    var body: some View {
        VStack(spacing: 0) {
            placeholderRow(width: 92)
            ForEach(Array(rows.enumerated()), id: \.offset) { index, title in
                divider
                HStack(spacing: 12) {
                    if index == 0 {
                        BrandMarkGlyph(size: 22)
                    }
                    Text(title)
                        .font(.system(size: 17))
                        .foregroundStyle(Palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    MiniSwitch(isOn: index < on)
                }
                .padding(.horizontal, 16)
                .frame(minHeight: 48)
            }
            divider
            placeholderRow(width: 64)
        }
        .background(Palette.page, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        // Settings speaks the iPhone's language, so its switches are on the
        // side iOS puts them.
        .environment(\.layoutDirection, MicrophoneQuestion.current().isRightToLeft ? .rightToLeft : .leftToRight)
        .padding(16)
        .background(Palette.soft, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.large, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
        .task(id: reduceMotion) {
            guard !reduceMotion else {
                on = rows.count
                return
            }
            while !Task.isCancelled {
                on = 0
                for count in 1...max(1, rows.count) {
                    guard (try? await Task.sleep(for: .seconds(count == 1 ? 1.1 : 0.8))) != nil else { return }
                    on = count
                }
                guard (try? await Task.sleep(for: .seconds(1.9))) != nil else { return }
            }
        }
    }

    private var divider: some View {
        Rectangle().fill(Palette.soft).frame(height: 1).padding(.leading, 16)
    }

    private func placeholderRow(width: CGFloat) -> some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous)
                .fill(Palette.soft)
                .frame(width: 22, height: 22)
            RoundedRectangle(cornerRadius: Bauspiel.Radius.small, style: .continuous)
                .fill(Palette.soft)
                .frame(width: width, height: 8)
            Spacer(minLength: 8)
        }
        .padding(.horizontal, 16)
        .frame(height: 40)
        .accessibilityHidden(true)
    }
}

/// The family's switch, drawn only: a block that slides in a slot.
private struct MiniSwitch: View {
    let isOn: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let width: CGFloat = 40, height: CGFloat = 24, inset: CGFloat = 3
        let side = height - 2 * inset
        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous)
                .fill(isOn ? Palette.ink : Palette.soft2)
            RoundedRectangle(cornerRadius: Bauspiel.Radius.small, style: .continuous)
                .fill(isOn ? Palette.onInk : Palette.grey)
                .frame(width: side, height: side)
                .offset(x: isOn ? width - inset - side : inset)
        }
        .frame(width: width, height: height)
        .animation(reduceMotion ? nil : Bauspiel.Motion.move, value: isOn)
        .accessibilityHidden(true)
    }
}

// MARK: - One scene for each thing the tour shows

struct OnboardingTourScene: View {
    let topic: IOSOnboardingTourTopic

    var body: some View {
        Group {
            switch topic {
            case .cleanUp: CleanUpScene()
            case .locked: LockedScene()
            case .anywhere: AnywhereScene()
            case .voiceMessages: VoiceMessagesScene()
            case .playback: PlaybackScene()
            case .search: SearchScene()
            case .words: WordsScene()
            case .rewrite: RewriteScene()
            case .mac: MacScene()
            case .languages: LanguagesScene()
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.soft, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.large, style: .continuous))
        .accessibilityHidden(true)
    }
}

/// A white card inside a scene.
private struct SceneCard<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) { content }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.page, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous))
    }
}

/// A grey bar standing for a line of someone's words.
private func wordsBar(_ width: CGFloat, colour: Color = Palette.soft3) -> some View {
    RoundedRectangle(cornerRadius: Bauspiel.Radius.small, style: .continuous)
        .fill(colour)
        .frame(width: width, height: 8)
}

private struct CleanUpScene: View {
    var body: some View {
        VStack(spacing: 8) {
            SceneCard {
                Text("you say")
                    .typeset(Bauspiel.Typography.smallLabel)
                    .foregroundStyle(Palette.grey)
                Text(IOSOnboardingDemo.spoken())
                    .typeset(Bauspiel.Typography.note)
                    .foregroundStyle(Palette.grey)
                    .fixedSize(horizontal: false, vertical: true)
                    .inItsOwnDirection(IOSOnboardingDemo.spoken())
            }
            SignView(sign: .writing, size: 14)
            SceneCard {
                Text("it types")
                    .typeset(Bauspiel.Typography.smallLabel)
                    .foregroundStyle(Palette.grey)
                Text(IOSOnboardingDemo.typed())
                    .typeset(Bauspiel.Typography.wordsSmall)
                    .foregroundStyle(Palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .inItsOwnDirection(IOSOnboardingDemo.typed())
            }
        }
    }
}

/// A locked screen: the take runs, and shows its time, never its words.
private struct LockedScene: View {
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "lock.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Palette.grey)
            Text(verbatim: "9:41")
                .font(.system(size: 44, weight: .semibold, design: .rounded))
                .foregroundStyle(Palette.ink)
            HStack(spacing: 12) {
                DemoSkyline(unit: 6)
                Text(verbatim: "0:42")
                    .typeset(Bauspiel.Typography.timer)
                    .foregroundStyle(Palette.ink)
                Spacer(minLength: 0)
                DrawnRecordBlock(recording: true, side: 24)
            }
            .padding(.horizontal, 16)
            .frame(height: 52)
            .background(Palette.page, in: Capsule(style: .continuous))
            .frame(maxWidth: 240)
        }
        .environment(\.layoutDirection, .leftToRight)
    }
}

/// The places a take can start without opening the app.
private struct AnywhereScene: View {
    private static let places = ["button.horizontal.top.press", "switch.2", "lock", "waveform"]

    var body: some View {
        VStack(spacing: 16) {
            DrawnRecordBlock(recording: false, side: 44)
            HStack(spacing: 10) {
                ForEach(Self.places, id: \.self) { symbol in
                    Image(systemName: symbol)
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(Palette.ink)
                        .frame(width: 52, height: 52)
                        .background(Palette.page, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous))
                }
            }
        }
    }
}

/// A message shared in, written out by speaker.
private struct VoiceMessagesScene: View {
    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Image("ic-share").resizable().frame(width: 20, height: 20)
                DemoSkyline(unit: 5)
                wordsBar(60)
                Spacer(minLength: 0)
            }
            .padding(12)
            .background(Palette.page, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous))
            SceneCard {
                speaker("1", bars: [150, 90], colour: Palette.blue)
                speaker("2", bars: [120], colour: Palette.green)
                speaker("1", bars: [70], colour: Palette.blue)
            }
        }
        .foregroundStyle(Palette.ink)
    }

    private func speaker(_ name: String, bars: [CGFloat], colour: Color) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(name)
                .typeset(Bauspiel.Typography.smallLabel)
                .foregroundStyle(Palette.onInk)
                .frame(width: 22, height: 22)
                .background(colour, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous))
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(bars.enumerated()), id: \.offset) { _, width in wordsBar(width) }
            }
            .padding(.top, 7)
        }
    }
}

/// A take's words, with the one being heard marked.
private struct PlaybackScene: View {
    var body: some View {
        let words = IOSOnboardingDemo.typed().split(separator: " ").map(String.init)
        let heard = words.indices.max { words[$0].count < words[$1].count } ?? 0
        VStack(spacing: 14) {
            SceneCard {
                HStack(spacing: 5) {
                    ForEach(Array(words.enumerated()), id: \.offset) { index, word in
                        Text(word)
                            .typeset(Bauspiel.Typography.wordsSmall)
                            .foregroundStyle(index == heard ? Palette.onInk : Palette.ink)
                            .padding(.horizontal, index == heard ? 4 : 0)
                            .background(index == heard ? Palette.ink : .clear, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.small))
                            .fixedSize()
                    }
                }
                .frame(maxWidth: .infinity)
                .minimumScaleFactor(0.6)
                .inItsOwnDirection(IOSOnboardingDemo.typed())
            }
            HStack(spacing: 10) {
                Image("ic-play").resizable().frame(width: 20, height: 20)
                ProgressBlocks(fraction: 0.62)
            }
            .foregroundStyle(Palette.ink)
            .environment(\.layoutDirection, .leftToRight)
        }
    }
}

/// A word looked for, and the take it is in.
private struct SearchScene: View {
    var body: some View {
        let typed = IOSOnboardingDemo.typed()
        let word = typed.split(separator: " ")
            .map { $0.trimmingCharacters(in: .punctuationCharacters) }
            .max { $0.count < $1.count } ?? ""
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Image("ic-search").resizable().frame(width: 20, height: 20)
                Text(word)
                    .typeset(Bauspiel.Typography.wordsSmall)
                    .foregroundStyle(Palette.ink)
                Rectangle().fill(Palette.ink).frame(width: 2, height: 22)
                Spacer(minLength: 0)
            }
            .padding(12)
            .background(Palette.page, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous))
            .inItsOwnDirection(word)
            SceneCard {
                Text(typed)
                    .typeset(Bauspiel.Typography.wordsSmall)
                    .foregroundStyle(Palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .inItsOwnDirection(typed)
                wordsBar(110)
            }
        }
        .foregroundStyle(Palette.ink)
    }
}

/// A name spelled right, and a short phrase that becomes a long one.
private struct WordsScene: View {
    var body: some View {
        VStack(spacing: 10) {
            pair(heard: "open ramble", written: "OpenRamble")
            pair(heard: String(localized: "my email"), written: "anna@example.com")
        }
    }

    private func pair(heard: String, written: String) -> some View {
        SceneCard {
            HStack(spacing: 10) {
                Text(heard)
                    .typeset(Bauspiel.Typography.wordsSmall)
                    .foregroundStyle(Palette.grey)
                    .fixedSize(horizontal: false, vertical: true)
                Image("ic-forward")
                    .resizable()
                    .frame(width: 16, height: 16)
                    .foregroundStyle(Palette.grey)
                    .flipsForRightToLeftLayoutDirection(true)
                // A name or an address never breaks; the spoken words wrap instead.
                Text(written)
                    .typeset(Bauspiel.Typography.label)
                    .foregroundStyle(Palette.ink)
                    .fixedSize()
                    .layoutPriority(1)
                Spacer(minLength: 0)
            }
        }
    }
}

/// One take, and what it can become.
private struct RewriteScene: View {
    private static let forms = ["text.alignleft", "list.bullet", "envelope", "globe"]

    var body: some View {
        VStack(spacing: 12) {
            SceneCard {
                wordsBar(170, colour: Palette.ink3)
                wordsBar(120, colour: Palette.ink3)
            }
            Image(systemName: "sparkles")
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(Palette.ink)
            HStack(spacing: 10) {
                ForEach(Self.forms, id: \.self) { symbol in
                    Image(systemName: symbol)
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(Palette.ink)
                        .frame(width: 48, height: 44)
                        .background(Palette.page, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous))
                }
            }
        }
    }
}

/// The iPhone and the Mac, passing a take one way and words the other.
private struct MacScene: View {
    var body: some View {
        HStack(spacing: 18) {
            Image(systemName: "iphone")
                .font(.system(size: 54, weight: .light))
            VStack(spacing: 10) {
                Image(systemName: "arrow.right")
                Image(systemName: "qrcode")
                    .font(.system(size: 22, weight: .regular))
                Image(systemName: "arrow.left")
            }
            .font(.system(size: 16, weight: .semibold))
            Image(systemName: "laptopcomputer")
                .font(.system(size: 64, weight: .light))
        }
        .foregroundStyle(Palette.ink)
        .environment(\.layoutDirection, .leftToRight)
    }
}

/// The same greeting in languages the iPhone hears. Nothing here is
/// translated: each word is already in its own language.
private struct LanguagesScene: View {
    private static let greetings = [
        "Hello", "Привет", "Γεια σου", "Bonjour", "Hola", "Hallo", "Ciao", "Cześć",
        "Olá", "Привіт", "Hej", "Ahoj", "Здравей", "Bună", "Szia", "Tere", "Moi",
        "Sveiki", "Labas", "Bok", "Živjo", "Bongu",
    ]

    var body: some View {
        FlowRows(spacing: 6) {
            ForEach(Self.greetings, id: \.self) { word in
                Text(word)
                    .typeset(Bauspiel.Typography.note)
                    .foregroundStyle(Palette.ink)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Palette.page, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous))
            }
        }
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
                subviews[index].place(at: CGPoint(x: x, y: y + (row.height - size.height) / 2), proposal: ProposedViewSize(size))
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
            let last = rows.count - 1
            let needed = rows[last].items.isEmpty ? size.width : rows[last].width + spacing + size.width
            if needed > width, !rows[last].items.isEmpty { rows.append(Row()) }
            let current = rows.count - 1
            rows[current].width = rows[current].items.isEmpty ? size.width : rows[current].width + spacing + size.width
            rows[current].height = max(rows[current].height, size.height)
            rows[current].items.append(index)
        }
        return rows
    }
}

// MARK: - The last screen

/// The four signs and what each one means, two by two.
struct SignsLegend: View {
    var body: some View {
        Grid(horizontalSpacing: 8, verticalSpacing: 8) {
            GridRow {
                sign(.listening, "listening", "It hears you.")
                sign(.writing, "writing", "Your speech is becoming text.")
            }
            GridRow {
                sign(.done, "done", "The words are in place.")
                sign(.needsYou, "needs you", "Something is waiting for you.")
            }
        }
    }

    private func sign(_ sign: Sign, _ title: LocalizedStringKey, _ meaning: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            SignView(sign: sign, size: 22)
            Text(title)
                .typeset(Bauspiel.Typography.label)
                .foregroundStyle(Palette.ink)
                .fixedSize(horizontal: false, vertical: true)
            Text(meaning)
                .typeset(Bauspiel.Typography.note)
                .foregroundStyle(Palette.grey)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Palette.soft, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.large, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}
