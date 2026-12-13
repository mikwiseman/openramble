import DictationCore
import OpenRambleKit
import SwiftUI
import UIKit

private enum Page {
    static let margin: CGFloat = 20
}

/// The first run, and its replay from Settings: what OpenRamble does, what it
/// needs, a first take, the keyboard, everything else, and where things are.
/// One question per screen; the decisions are in `OnboardingStep.swift`.
struct IOSOnboardingFlowView: View {
    /// Set while the person is away in Settings from the keyboard step:
    /// turning on Full Access ends the app, and this brings them back there.
    static let waitsOnKeyboardKey = "iosOnboardingWaitsOnKeyboard"

    let isReplay: Bool
    let onFinish: () -> Void

    @Environment(Dictation.self) private var dictation
    @Environment(TakeStore.self) private var store
    @Environment(ModelSetup.self) private var setup
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var step: IOSOnboardingStep
    @State private var movingForward = true
    @State private var microphone = MicrophoneAccess.current
    @State private var pace = DownloadPace()
    @State private var initialTakeIDs: Set<Take.ID> = []
    @State private var trialTakeID: Take.ID?
    @State private var trialSkipped = false
    @State private var keyboardReady = KeyboardBridge.hasKeyboardArrived()
    @State private var visitedKeyboardSettings: Bool
    @AppStorage(Self.waitsOnKeyboardKey) private var waitsOnKeyboard = false
    @State private var keyboardTrial = ""
    @FocusState private var keyboardTrialFocused: Bool
    @State private var tourTopic: IOSOnboardingTourTopic = .cleanUp
    @State private var tourPlaysByItself = true
    @State private var tourForward = true
    @State private var showsGuide = false

    init(initialStep: IOSOnboardingStep = .welcome, isReplay: Bool = false, onFinish: @escaping () -> Void) {
        self.isReplay = isReplay
        self.onFinish = onFinish
        _step = State(initialValue: initialStep)
        // Only a walkthrough brought back from Settings starts at the keyboard.
        _visitedKeyboardSettings = State(initialValue: initialStep == .keyboard)
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            GeometryReader { proxy in
                ScrollView {
                    VStack(spacing: 16) {
                        stepContent
                        // A long hint at accessibility sizes can take up the
                        // entire viewport. Keep only the action pinned.
                        if dynamicTypeSize.isAccessibilitySize, footnote != nil {
                            actionNote
                        }
                    }
                    .padding(.horizontal, Page.margin)
                    .padding(.vertical, 16)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: proxy.size.height)
                }
                .scrollIndicators(.automatic)
                .scrollBounceBehavior(.basedOnSize)
                .scrollDismissesKeyboard(.interactively)
            }
            .id(step)
            .transition(
                reduceMotion
                    ? .opacity
                    : .asymmetric(
                        insertion: .move(edge: movingForward ? .trailing : .leading).combined(with: .opacity),
                        removal: .move(edge: movingForward ? .leading : .trailing).combined(with: .opacity)
                    )
            )
            footer
        }
        .background(Bauspiel.Palette.page)
        .sensoryFeedback(trigger: dictation.isRecording) { _, recording in recording ? .start : .stop }
        .sensoryFeedback(.success, trigger: dictation.wordsArrived)
        .sensoryFeedback(.success, trigger: keyboardReady) { _, ready in ready }
        .sensoryFeedback(.success, trigger: microphone) { _, access in access == .granted }
        .onAppear { initialTakeIDs = Set(store.takes.map(\.id)) }
        .onChange(of: step) { waitsOnKeyboard = false }
        .onDisappear { waitsOnKeyboard = false }
        .onChange(of: store.takes.map(\.id)) { _, ids in
            if let newest = ids.last(where: { !initialTakeIDs.contains($0) }) {
                trialTakeID = newest
            }
        }
        .onChange(of: setup.phase, initial: true) { _, phase in
            if case let .downloading(received, _) = phase {
                pace.note(received: received, at: Date.now.timeIntervalSinceReferenceDate)
            } else {
                pace = DownloadPace()
            }
        }
        // Back from Settings: the switches may have changed there.
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            microphone = MicrophoneAccess.current
            keyboardReady = KeyboardBridge.hasKeyboardArrived()
        }
        // Setup moves on a moment after its last item lands.
        .task(id: IOSOnboardingPolicy.advancesBySelf(step: step, conditions: conditions)) {
            guard IOSOnboardingPolicy.advancesBySelf(step: step, conditions: conditions) else { return }
            guard (try? await Task.sleep(for: .seconds(1.1))) != nil else { return }
            forward()
        }
        // The keyboard says it has arrived by leaving a mark in the shared
        // folder; it cannot reach the app any other way.
        .task(id: step == .keyboard && !keyboardReady) {
            guard step == .keyboard else { return }
            while !keyboardReady {
                guard (try? await Task.sleep(for: .seconds(0.5))) != nil else { return }
                if KeyboardBridge.hasKeyboardArrived() {
                    withAnimation(reduceMotion ? nil : Bauspiel.Motion.doneIn) { keyboardReady = true }
                }
            }
        }
        .sheet(isPresented: $showsGuide) {
            IOSFeatureGuideSheet()
        }
    }

    // MARK: - What the flow knows

    private var conditions: IOSOnboardingConditions {
        IOSOnboardingConditions(
            microphone: microphone,
            model: modelProgress,
            isRecording: dictation.isRecording,
            trialDone: trialSucceeded || trialSkipped,
            keyboardReady: keyboardReady,
            isReplay: isReplay
        )
    }

    private var modelProgress: IOSModelProgress {
        switch setup.phase {
        case .absent: return .absent
        case .downloading: return .downloading
        case .checking, .verifying, .removing: return .verifying
        case .failed: return .failed
        case .ready: return .ready
        }
    }

    private var downloadSize: String { DownloadPace.size(setup.byteCount) }

    private var activeTrialTake: Take? {
        trialTakeID.flatMap { store.take($0) }
    }

    private var trialSucceeded: Bool {
        guard let take = activeTrialTake else { return false }
        return take.hasWords && take.state != .writing
    }

    private var setupAction: IOSOnboardingSetupAction { IOSOnboardingSetupAction.current(conditions) }

    private var blockReason: String? { IOSOnboardingGate.blockReason(step: step, conditions: conditions) }

    // MARK: - Around every step

    private var topBar: some View {
        let layout = dynamicTypeSize.isAccessibilitySize && step.hasPrevious
            ? AnyLayout(VStackLayout(spacing: 8))
            : AnyLayout(ZStackLayout())
        return layout {
            HStack(spacing: 4) {
                ForEach(IOSOnboardingStep.allCases, id: \.self) { candidate in
                    Capsule()
                        .fill(candidate == step ? Bauspiel.Palette.ink : candidate.rawValue < step.rawValue ? Bauspiel.Palette.grey : Bauspiel.Palette.soft3)
                        .frame(width: candidate == step ? 18 : 6, height: 6)
                }
            }
            .animation(reduceMotion ? nil : Bauspiel.Motion.slide, value: step)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(step.progressAccessibilityLabel)

            HStack {
                if step.hasPrevious {
                    Button("Back") { back() }
                        .buttonStyle(.quiet)
                        .disabled(dictation.isRecording)
                }
                Spacer()
                if IOSOnboardingPolicy.offersSkip(step: step, conditions: conditions) {
                    Button("Skip") { skip() }
                        .buttonStyle(.quiet)
                        .disabled(dictation.isRecording)
                }
            }
        }
        .frame(minHeight: Bauspiel.Size.target)
        .padding(.horizontal, Page.margin - Bauspiel.Size.quietPadding)
        .padding(.top, 4)
    }

    /// Explain an unavailable action or download size beside the button.
    private var footer: some View {
        VStack(spacing: 8) {
            Button(primaryTitle) { primary() }
                .buttonStyle(.inkWide)
                .minimumScaleFactor(0.7)
                .disabled(blockReason != nil)
                .accessibilityHint(blockReason ?? "")
            if !dynamicTypeSize.isAccessibilitySize {
                actionNote
            }
        }
        .padding(.horizontal, Page.margin)
        .padding(.top, 8)
        .padding(.bottom, 8)
        .animation(reduceMotion ? nil : Bauspiel.Motion.quick, value: footnote)
    }

    private var actionNote: some View {
        Text(footnote ?? " ")
            .typeset(Bauspiel.Typography.note)
            .foregroundStyle(Bauspiel.Palette.grey)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity)
            .accessibilityHidden(footnote == nil)
    }

    private var primaryTitle: String {
        switch step {
        case .setup: return setupAction.title(downloadSize: downloadSize)
        case .keyboard where !keyboardReady: return String(localized: "Open Settings")
        default: return step.primaryTitle(model: modelProgress, downloadSize: downloadSize)
        }
    }

    private var footnote: String? {
        blockReason ?? step.costNote(model: modelProgress)
    }

    @ViewBuilder private var stepContent: some View {
        switch step {
        case .welcome: welcome
        case .setup: setupStep
        case .tryIt: tryIt
        case .keyboard: keyboard
        case .tour: tour
        case .ready: ready
        }
    }

    // MARK: - 1. What it does

    private var welcome: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                BrandMarkGlyph(size: 22)
                Text(verbatim: "OpenRamble")
                    .typeset(Bauspiel.Typography.heading)
                    .foregroundStyle(Bauspiel.Palette.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
            }
            .accessibilityElement(children: .combine)

            Spacer(minLength: 24)

            Text("Tap, speak, tap again")
                .typeset(Bauspiel.Typography.display)
                .foregroundStyle(Bauspiel.Palette.ink)
                .multilineTextAlignment(.center)
                .minimumScaleFactor(0.7)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)

            Text("Turn your voice into text.")
                .typeset(Bauspiel.Typography.wordsSmall)
                .foregroundStyle(Bauspiel.Palette.grey)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 8)

            WelcomeDemoStage()
                .padding(.top, 28)

            Spacer(minLength: 24)

            promise(text: String(localized: "Your recordings stay on this iPhone."))
        }
    }

    /// A promise, under the thing it is about: a sign and one plain sentence.
    /// The block tools have no phone, so "on this iPhone" draws Apple's.
    private func promise(tool: String? = nil, text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Group {
                if let tool {
                    Image(tool).resizable()
                } else {
                    Image(systemName: "iphone").resizable().scaledToFit().fontWeight(.medium)
                }
            }
            .frame(width: 16, height: 16)
            .foregroundStyle(Bauspiel.Palette.grey)
            .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
            .accessibilityHidden(true)
            Text(text)
                .typeset(Bauspiel.Typography.note)
                .foregroundStyle(Bauspiel.Palette.grey)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - 2. What it needs

    private var setupStep: some View {
        let task = IOSOnboardingSetupTask.current(conditions)
        return VStack(spacing: 0) {
            SetupTracker(conditions: conditions)
                .padding(.bottom, 24)
            Group {
                switch task {
                case .microphone: microphoneTask
                case .voice: voiceTask
                case nil: setupDone
                }
            }
            .id(task)
            .transition(reduceMotion ? .identity : .opacity)
            .frame(maxHeight: .infinity)

            // The download keeps going under the microphone question, and
            // says so, so nobody wonders whether it started.
            if task == .microphone, let line = modelLine {
                HStack(spacing: 8) {
                    SignView(sign: .writing, size: 16)
                    Text(line)
                        .typeset(Bauspiel.Typography.note)
                        .foregroundStyle(Bauspiel.Palette.grey)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .padding(.top, 16)
                .accessibilityElement(children: .combine)
            }
        }
        .animation(reduceMotion ? nil : Bauspiel.Motion.slide, value: task)
    }

    /// The model's progress in one line, while it is on its way.
    private var modelLine: String? {
        switch setup.phase {
        case let .downloading(received, total):
            return String(localized: "Voice model · \(DownloadPace.sizes(received: received, total: total))")
        case .verifying:
            return String(localized: "Voice model · \(String(localized: "Getting ready"))")
        default:
            return nil
        }
    }

    private var microphoneTask: some View {
        VStack(spacing: 0) {
            if microphone == .denied {
                StepHeader(
                    title: "Turn the microphone on",
                    subtitle: "iOS has the microphone turned off for OpenRamble. Turn it on in Settings, then come back."
                )
                SettingsSwitchPicture(
                    rows: [String(localized: "Microphone")],
                    spoken: String(localized: "In Settings, turn on Microphone.")
                )
                .padding(.top, 24)
            } else {
                let question = MicrophoneQuestion.current()
                StepHeader(
                    title: "First, your microphone",
                    subtitle: "OpenRamble listens only while you record."
                )
                MicrophoneAlertPicture(question: question, message: Self.microphonePurpose)
                    .padding(.top, 24)
                Text("iOS will ask once. Choose “\(question.allow)”.")
                    .typeset(Bauspiel.Typography.body)
                    .foregroundStyle(Bauspiel.Palette.ink)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 14)
            }
            promise(tool: "ic-microphone", text: String(localized: "Your recordings stay on this iPhone."))
                .padding(.top, 18)
            Spacer(minLength: 0)
        }
    }

    /// What iOS shows under its question: the app's own reason, as written
    /// for the system in the person's language.
    private static var microphonePurpose: String? {
        Bundle.main.localizedInfoDictionary?["NSMicrophoneUsageDescription"] as? String
            ?? Bundle.main.infoDictionary?["NSMicrophoneUsageDescription"] as? String
    }

    private var voiceTask: some View {
        VStack(spacing: 0) {
            StepHeader(
                title: "Almost there",
                subtitle: modelProgress == .downloading || modelProgress == .verifying
                    ? "The voice model is finishing its download. This happens once."
                    : "Download once, then dictate offline."
            )
            modelStatus
                .padding(.top, 28)
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder private var modelStatus: some View {
        switch setup.phase {
        case let .downloading(received, total):
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let now = context.date.timeIntervalSinceReferenceDate
                let stalled = pace.isStalled(at: now)
                VStack(spacing: 10) {
                    ProgressBlocks(fraction: Double(received) / Double(max(total, 1)), stalled: stalled)
                    Text(DownloadPace.sizes(received: received, total: total))
                        .typeset(Bauspiel.Typography.meta)
                        .foregroundStyle(Bauspiel.Palette.grey)
                    if stalled {
                        Text("Waiting for the network")
                            .typeset(Bauspiel.Typography.smallLabel)
                            .foregroundStyle(Bauspiel.Palette.ink)
                    } else if let left = pace.left(total: total, at: now) {
                        Text(left)
                            .typeset(Bauspiel.Typography.meta)
                            .foregroundStyle(Bauspiel.Palette.grey)
                    }
                    Text("You can leave the app. The download carries on.")
                        .typeset(Bauspiel.Typography.note)
                        .foregroundStyle(Bauspiel.Palette.grey)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
        case .checking, .verifying, .removing:
            HStack(spacing: 8) {
                SignView(sign: .writing, size: 24)
                Text("Getting ready")
                    .typeset(Bauspiel.Typography.labelCompact)
                    .foregroundStyle(Bauspiel.Palette.ink)
            }
            .accessibilityElement(children: .combine)
        case let .failed(message, detail):
            VStack(spacing: 12) {
                SignView(sign: .needsYou, size: 32)
                Text(message)
                    .typeset(Bauspiel.Typography.body)
                    .foregroundStyle(Bauspiel.Palette.ink)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                if let detail {
                    FailureDetail(text: detail)
                }
            }
        case .absent, .ready:
            EmptyView()
        }
    }

    private var setupDone: some View {
        VStack(spacing: 0) {
            SignView(sign: .done, size: 40)
                .padding(.bottom, 18)
            StepHeader(title: "Everything is set", subtitle: "Next: your first take.")
        }
    }

    // MARK: - 3. The first take

    private var tryIt: some View {
        VStack(spacing: 16) {
            StepHeader(title: "Now say something", subtitle: "Tap Record to start. Tap Stop to finish.")

            VStack(alignment: .leading, spacing: 8) {
                trialState
                trialWords
            }
            .padding(16)
            .frame(maxWidth: .infinity, minHeight: 150, alignment: .topLeading)
            .background(Bauspiel.Palette.soft, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.large, style: .continuous))

            Text(trialSucceeded && dictation.copiesEachTake
                 ? String(localized: "Your words are copied too, so you can paste them anywhere.")
                 : IOSOnboardingDemo.note())
                .typeset(Bauspiel.Typography.note)
                .foregroundStyle(Bauspiel.Palette.grey)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 8)

            // The meter's place is kept while it is hidden, so the block
            // stays under the finger that taps it again.
            VStack(spacing: 12) {
                LiveSkyline(levels: dictation.levels, live: dictation.isRecording, showsLabel: false)
                    .opacity(dictation.isRecording ? 1 : 0)
                    .accessibilityHidden(!dictation.isRecording)
                RecordBlock(recording: dictation.isRecording) {
                    Task { await dictation.toggle() }
                }
            }
            .animation(reduceMotion ? nil : Bauspiel.Motion.move, value: dictation.isRecording)
        }
    }

    /// What the try-out is doing, as a sign and a word.
    @ViewBuilder private var trialState: some View {
        HStack(spacing: 8) {
            if dictation.isRecording {
                SignView(sign: .listening, size: 16)
                stateWord("Listening")
            } else if let take = activeTrialTake, take.state == .writing {
                WritingStatus(title: WritingLine.label(for: dictation.progress[take.id]))
            } else if trialSucceeded {
                SignView(sign: .done, size: 16)
                    .transition(reduceMotion ? .opacity : .scale(scale: Bauspiel.Motion.doneScale).combined(with: .opacity))
                stateWord("It works")
            } else if activeTrialTake?.state == .silent {
                stateWord("No speech detected", grey: true)
            } else if case .some(.failed) = activeTrialTake?.state {
                SignView(sign: .needsYou, size: 16)
                stateWord("Couldn’t transcribe")
            } else {
                stateWord("Try saying", grey: true)
            }
        }
        .frame(minHeight: 20)
        .animation(reduceMotion ? nil : Bauspiel.Motion.doneIn, value: trialSucceeded)
        .accessibilityElement(children: .combine)
    }

    private func stateWord(_ word: LocalizedStringKey, grey: Bool = false) -> some View {
        stateWord(Text(word), grey: grey)
    }

    private func stateWord(_ word: Text, grey: Bool = false) -> some View {
        word
            .typeset(Bauspiel.Typography.smallLabel)
            .foregroundStyle(grey ? Bauspiel.Palette.grey : Bauspiel.Palette.ink)
    }

    @ViewBuilder private var trialWords: some View {
        let settled = dictation.live?.settled ?? ""
        let tentative = dictation.live?.tentative ?? ""
        if dictation.isRecording, !settled.isEmpty || !tentative.isEmpty {
            Text(LivePage.words(settled: settled, tentative: tentative))
                .typeset(Bauspiel.Typography.words)
                .inItsOwnDirection(settled + tentative)
        } else if !dictation.isRecording, let take = activeTrialTake, take.hasWords {
            Text(take.text)
                .typeset(Bauspiel.Typography.words)
                .foregroundStyle(Bauspiel.Palette.ink)
                .fixedSize(horizontal: false, vertical: true)
                .inItsOwnDirection(take.text)
        } else if !dictation.isRecording, let take = activeTrialTake, take.state == .writing,
                  let draft = dictation.drafts[take.id], !draft.isEmpty {
            Text(draft)
                .typeset(Bauspiel.Typography.words)
                .foregroundStyle(Bauspiel.Palette.grey)
                .fixedSize(horizontal: false, vertical: true)
                .inItsOwnDirection(draft)
        } else {
            Text(IOSOnboardingDemo.suggestion())
                .typeset(Bauspiel.Typography.words)
                .foregroundStyle(Bauspiel.Palette.grey)
                .fixedSize(horizontal: false, vertical: true)
                .inItsOwnDirection(IOSOnboardingDemo.suggestion())
        }
    }

    // MARK: - 4. The keyboard, for every other app

    @ViewBuilder private var keyboard: some View {
        if keyboardReady {
            VStack(spacing: 0) {
                SignView(sign: .done, size: 40)
                    .padding(.bottom, 18)
                StepHeader(
                    title: "The keyboard is ready",
                    subtitle: "In any app, touch and hold 🌐 and choose OpenRamble. Then tap Speak and talk."
                )
                if visitedKeyboardSettings {
                    keyboardTrialField
                        .padding(.top, 24)
                }
                Spacer(minLength: 0)
            }
        } else {
            VStack(spacing: 0) {
                StepHeader(
                    title: "Set up the keyboard",
                    subtitle: "Dictate in Messages, Mail and Notes."
                )
                if visitedKeyboardSettings {
                    keyboardTrialField
                        .padding(.top, 20)
                } else {
                    SettingsSwitchPicture(
                        rows: ["OpenRamble", String(localized: "Allow Full Access")],
                        spoken: String(localized: "In Settings, tap Keyboards, then turn on OpenRamble and Allow Full Access.")
                    )
                    .padding(.top, 20)
                }
                VStack(alignment: .leading, spacing: 10) {
                    numbered(1, String(localized: "Tap “Open Settings” below."))
                    numbered(2, String(localized: "Tap Keyboards."))
                    numbered(3, String(localized: "Turn on OpenRamble, then Allow Full Access."))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 20)
                promise(tool: "ic-key", text: String(localized: "Full Access lets the keyboard use the voice model and recent takes on this iPhone."))
                    .padding(.top, 18)
                Spacer(minLength: 0)
            }
        }
    }

    /// A field to switch keyboards in, once the person is back from Settings.
    /// Its hint lies under the field and sets its height, since a prompt or
    /// an overlay is cut to the field's one line; the whole block focuses it.
    private var keyboardTrialField: some View {
        let hint = Text("Tap here, then touch and hold 🌐 and choose OpenRamble.")
        return FieldBlock(focused: keyboardTrialFocused) {
            ZStack(alignment: .topLeading) {
                hint
                    .typeset(Bauspiel.Typography.body)
                    .foregroundStyle(Bauspiel.Palette.grey)
                    .fixedSize(horizontal: false, vertical: true)
                    .opacity(keyboardTrial.isEmpty ? 1 : 0)
                    .accessibilityHidden(true)
                TextField(text: $keyboardTrial, prompt: Text(verbatim: ""), axis: .vertical) { hint }
                    .typeset(Bauspiel.Typography.body)
                    .foregroundStyle(Bauspiel.Palette.ink)
                    .lineLimit(1...5)
                    .focused($keyboardTrialFocused)
            }
            .padding(.vertical, 12)
        }
        .contentShape(.rect)
        .onTapGesture { keyboardTrialFocused = true }
    }

    private func numbered(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(number, format: .number)
                .typeset(Bauspiel.Typography.smallLabel)
                .foregroundStyle(Bauspiel.Palette.ink)
                .frame(width: 24, height: 24)
                .background(Bauspiel.Palette.soft, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous))
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 5 }
            Text(text)
                .typeset(Bauspiel.Typography.body)
                .foregroundStyle(Bauspiel.Palette.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: - 5. Everything else

    private var tour: some View {
        VStack(spacing: 16) {
            StepHeader(title: "And there’s more", subtitle: "A quick look at the rest. All of it runs on this iPhone.")

            ZStack(alignment: .topLeading) {
                // Every topic's words, unseen, hold the height of the longest,
                // so the blocks below stay put as the tour turns.
                ZStack(alignment: .topLeading) {
                    ForEach(IOSOnboardingTourTopic.allCases, id: \.self) { tourWords($0) }
                }
                .padding(.top, 230)
                .hidden()
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 10) {
                    OnboardingTourScene(topic: tourTopic)
                        .frame(height: 220)
                    tourWords(tourTopic)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .id(tourTopic)
                .transition(
                    reduceMotion
                        ? .opacity
                        : .asymmetric(
                            insertion: .move(edge: tourForward ? .trailing : .leading).combined(with: .opacity),
                            removal: .move(edge: tourForward ? .leading : .trailing).combined(with: .opacity)
                        )
                )
            }
            .contentShape(.rect)
            .gesture(
                DragGesture(minimumDistance: 24)
                    .onEnded { value in
                        // A swipe toward the start of the line goes on, as a
                        // page turns: leftward here, rightward in Hebrew.
                        let toStart = value.translation.width < 0
                        let goesOn = toStart != (UIApplication.shared.userInterfaceLayoutDirection == .rightToLeft)
                        guard abs(value.translation.width) > 40 else { return }
                        turnTour(by: goesOn ? 1 : -1)
                    }
            )
            .accessibilityElement(children: .combine)
            .accessibilityAdjustableAction { direction in
                turnTour(by: direction == .increment ? 1 : -1)
            }

            tourBlocks

            Spacer(minLength: 0)

            Button("Open the full guide") {
                tourPlaysByItself = false
                showsGuide = true
            }
            .buttonStyle(.quiet)
        }
        .clipped()
        // Until the person touches it, the tour walks through itself once, so
        // someone who only watches still sees what there is.
        .task(id: tourPlaysByItself) {
            guard tourPlaysByItself, !reduceMotion else { return }
            let all = IOSOnboardingTourTopic.allCases
            while let index = all.firstIndex(of: tourTopic), index < all.count - 1 {
                guard (try? await Task.sleep(for: .seconds(5))) != nil, tourPlaysByItself else { return }
                tourForward = true
                withAnimation(Bauspiel.Motion.slide) { tourTopic = all[index + 1] }
            }
            tourPlaysByItself = false
        }
    }

    private func tourWords(_ topic: IOSOnboardingTourTopic) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(topic.title)
                .typeset(Bauspiel.Typography.heading)
                .foregroundStyle(Bauspiel.Palette.ink)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text(topic.detail)
                .typeset(Bauspiel.Typography.body)
                .foregroundStyle(Bauspiel.Palette.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// One block for each topic, the open one wide; each opens its topic.
    private var tourBlocks: some View {
        HStack(spacing: 4) {
            ForEach(Array(IOSOnboardingTourTopic.allCases.enumerated()), id: \.element) { index, topic in
                Button {
                    tourPlaysByItself = false
                    let all = IOSOnboardingTourTopic.allCases
                    tourForward = index > (all.firstIndex(of: tourTopic) ?? 0)
                    withAnimation(reduceMotion ? nil : Bauspiel.Motion.slide) { tourTopic = topic }
                } label: {
                    RoundedRectangle(cornerRadius: Bauspiel.Radius.small, style: .continuous)
                        .fill(topic == tourTopic ? Bauspiel.Palette.ink : Bauspiel.Palette.soft3)
                        .frame(width: topic == tourTopic ? 16 : 8, height: 8)
                        .frame(height: Bauspiel.Size.target)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(topic.title)
            }
        }
        .animation(reduceMotion ? nil : Bauspiel.Motion.slide, value: tourTopic)
    }

    private func turnTour(by offset: Int) {
        tourPlaysByItself = false
        let all = IOSOnboardingTourTopic.allCases
        guard let index = all.firstIndex(of: tourTopic), all.indices.contains(index + offset) else { return }
        tourForward = offset > 0
        withAnimation(reduceMotion ? nil : Bauspiel.Motion.slide) { tourTopic = all[index + offset] }
    }

    // MARK: - 6. Where things are

    private var ready: some View {
        VStack(spacing: 0) {
            StepHeader(
                title: "You’re all set",
                subtitle: "Tap Record to start. Tap Stop to finish."
            )
            Text("Four signs, four meanings")
                .typeset(Bauspiel.Typography.smallLabel)
                .foregroundStyle(Bauspiel.Palette.grey)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 28)
                .padding(.bottom, 8)
                .accessibilityAddTraits(.isHeader)
            SignsLegend()
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 20)
            Text("You can replay this walkthrough anytime from Settings.")
                .typeset(Bauspiel.Typography.note)
                .foregroundStyle(Bauspiel.Palette.grey)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Moving

    private func primary() {
        switch step {
        case .welcome:
            if step.downloadsOnContinue(model: modelProgress) { setup.download() }
            forward()
        case .setup:
            perform(setupAction)
        case .keyboard where !keyboardReady:
            openKeyboardSettings()
        case .ready:
            finish()
        case .tryIt, .keyboard, .tour:
            forward()
        }
    }

    private func perform(_ action: IOSOnboardingSetupAction) {
        switch action {
        case .askMicrophone:
            Task {
                let answer = await MicrophoneAccess.ask()
                withAnimation(reduceMotion ? nil : Bauspiel.Motion.slide) { microphone = answer }
            }
        case .openSettings:
            openSettings()
        case .download, .retryDownload:
            setup.download()
        case .wait:
            break
        case .next:
            forward()
        }
    }

    private func openKeyboardSettings() {
        visitedKeyboardSettings = true
        waitsOnKeyboard = true
        openSettings()
    }

    private func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }

    private func skip() {
        if step == .tryIt { trialSkipped = true }
        forward()
    }

    private func forward() {
        guard let next = step.next else { return finish() }
        keyboardTrialFocused = false
        movingForward = true
        withAnimation(reduceMotion ? nil : Bauspiel.Motion.slide) { step = next }
    }

    private func back() {
        guard let previous = step.previous else { return }
        keyboardTrialFocused = false
        movingForward = false
        withAnimation(reduceMotion ? nil : Bauspiel.Motion.slide) { step = previous }
    }

    private func finish() {
        guard !dictation.isRecording else { return }
        onFinish()
    }
}

/// A step's title in the label face, and one line under it, centred.
private struct StepHeader: View {
    let title: LocalizedStringKey
    let subtitle: LocalizedStringKey

    var body: some View {
        VStack(spacing: 8) {
            Text(title)
                .typeset(Bauspiel.Typography.title)
                .foregroundStyle(Bauspiel.Palette.ink)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text(subtitle)
                .typeset(Bauspiel.Typography.wordsSmall)
                .foregroundStyle(Bauspiel.Palette.grey)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
    }
}

/// What setup needs, in a row: done, now, later. It answers "how much is
/// left?" without a sentence.
private struct SetupTracker: View {
    let conditions: IOSOnboardingConditions
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let current = IOSOnboardingSetupTask.current(conditions)
        HStack(spacing: 6) {
            ForEach(IOSOnboardingSetupTask.allCases) { task in
                let isDone = task.isDone(conditions)
                let isCurrent = task == current
                HStack(spacing: 6) {
                    if isDone {
                        SignView(sign: .done, size: 14)
                            .transition(reduceMotion ? .opacity : .scale(scale: Bauspiel.Motion.doneScale).combined(with: .opacity))
                    } else {
                        RoundedRectangle(cornerRadius: Bauspiel.Radius.small, style: .continuous)
                            .fill(isCurrent ? Bauspiel.Palette.ink : Bauspiel.Palette.soft3)
                            .frame(width: 8, height: 8)
                            .frame(width: 14, height: 14)
                    }
                    Text(task.title)
                        .typeset(Bauspiel.Typography.smallLabel)
                        .foregroundStyle(isDone || isCurrent ? Bauspiel.Palette.ink : Bauspiel.Palette.grey)
                        .lineLimit(1)
                }
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(
                    isCurrent ? Bauspiel.Palette.soft : Color.clear,
                    in: RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous)
                )
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(task.title)
                .accessibilityValue(isDone ? String(localized: "Done") : "")
                .accessibilityAddTraits(isCurrent ? .isSelected : [])
            }
        }
        .animation(reduceMotion ? nil : Bauspiel.Motion.doneIn, value: current)
    }
}

/// Chapters of the iPhone feature guide, shared between onboarding and Settings.
enum IOSFeatureGuideTopic: String, CaseIterable, Identifiable, Sendable {
    case dictation
    case everywhere
    case playbackAndNotes
    case rewriteAndMac
    case privacy

    var id: Self { self }

    var title: String {
        switch self {
        case .dictation: return String(localized: "Dictation")
        case .everywhere: return String(localized: "Any app")
        case .playbackAndNotes: return String(localized: "Voice notes")
        case .rewriteAndMac: return String(localized: "Rewrite and Mac")
        case .privacy: return String(localized: "Privacy")
        }
    }
}

/// The guide on its own, opened from the more button and from Settings.
struct IOSFeatureGuideSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var selectedTopic: IOSFeatureGuideTopic = .dictation

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text("How each feature works on this iPhone, offline.")
                        .typeset(Bauspiel.Typography.note)
                        .foregroundStyle(Bauspiel.Palette.grey)
                        .padding(.horizontal, Page.margin)

                    IOSFeatureGuideContent(selectedTopic: $selectedTopic)
                }
                .padding(.top, 8)
                .padding(.bottom, 32)
            }
            .background(Bauspiel.Palette.page)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Text("How It Works")
                        .typeset(Bauspiel.Typography.label)
                        .foregroundStyle(Bauspiel.Palette.ink)
                        .accessibilityAddTraits(.isHeader)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") { dismiss() }
                }
            }
            .navigationBarTitleDisplayMode(.inline)
        }
        .tint(Bauspiel.Palette.ink)
        .presentationDetents([.large])
    }
}

/// The feature guide, by topic, for the walkthrough and the sheet.
struct IOSFeatureGuideContent: View {
    @Binding var selectedTopic: IOSFeatureGuideTopic
    @State private var showCleaned = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            ScrollView(.horizontal) {
                Switcher(
                    options: IOSFeatureGuideTopic.allCases.map { ($0, $0.title) },
                    selection: $selectedTopic,
                    label: "Topic"
                )
                .fixedSize()
                .padding(.horizontal, Page.margin)
            }
            .scrollIndicators(.hidden)

            VStack(alignment: .leading, spacing: 32) {
                switch selectedTopic {
                case .dictation: dictationCards
                case .everywhere: everywhereCards
                case .playbackAndNotes: playbackAndNotesCards
                case .rewriteAndMac: rewriteAndMacCards
                case .privacy: privacyCards
                }
            }
            .padding(.horizontal, Page.margin)
            .id(selectedTopic)
            .transition(.opacity)
            .animation(reduceMotion ? nil : Bauspiel.Motion.quick, value: selectedTopic)
        }
    }

    // MARK: - Topic 1: Dictation

    private var dictationCards: some View {
        VStack(alignment: .leading, spacing: 32) {
            IOSGuideCard(title: "Live words") {
                IOSGuideRow(
                    title: "Words appear while you speak",
                    detail: "Press the record button and talk. Confirmed words appear as you speak, and long recordings write piece by piece."
                )
                IOSGuideRow(
                    title: "Keeps listening when locked",
                    detail: "Recognition runs on the iPhone processor with OpenRamble’s own engine, so you can lock the screen or switch apps while recording."
                )
                IOSGuideRow(
                    title: "25 European languages detected automatically",
                    detail: "Speak English, Russian, German, French, Spanish, Italian, Polish, Ukrainian, or 17 more, one language per take, without changing a setting."
                )
            }

            IOSGuideCard(title: "Clean Verbatim") {
                Text("When you speak English or Russian, rule-based cleanup drops hesitations, stutters, and spoken corrections while keeping your own wording.")
                    .typeset(Bauspiel.Typography.note)
                    .foregroundStyle(Bauspiel.Palette.grey)
                    .fixedSize(horizontal: false, vertical: true)

                Switcher(
                    options: [(false, String(localized: "Said")), (true, String(localized: "Written"))],
                    selection: $showCleaned,
                    label: "Comparison"
                )

                VStack(alignment: .leading, spacing: 4) {
                    iosExampleBox(
                        label: "Correction",
                        raw: String(localized: "Um, let's meet Tuesday, scratch that, let's meet Wednesday."),
                        cleaned: String(localized: "Let's meet Wednesday.")
                    )
                    iosExampleBox(
                        label: "Email address",
                        raw: String(localized: "Send it to john dot smith at example dot com."),
                        cleaned: String(localized: "Send it to john.smith@example.com.")
                    )
                    // Russian in every language: it shows Russian being cleaned.
                    iosExampleBox(
                        label: "Russian fillers",
                        raw: "Мы, э, думаем, что, ээ, надо подождать.",
                        cleaned: "Мы думаем, что надо подождать."
                    )
                }
            }

            IOSGuideCard(title: "Spoken commands") {
                IOSGuideRow(
                    title: "“Scratch that” or “отмени последнее”",
                    detail: "Removes the phrase or sentence you said right before it."
                )
                IOSGuideRow(
                    title: "“New paragraph” and “new line”",
                    detail: "Starts a new paragraph or adds a line break. Also works in Russian as “новый абзац” and “новая строка”."
                )
                IOSGuideRow(
                    title: "“Bullet point” or “новый пункт”",
                    detail: "Formats spoken items into a clean bulleted list."
                )
            }
        }
    }

    /// The label belongs to the interface; the example is something said, so
    /// it reads in its own language's direction.
    private func iosExampleBox(label: LocalizedStringKey, raw: String, cleaned: String) -> some View {
        let words = showCleaned ? cleaned : raw
        return VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .typeset(Bauspiel.Typography.smallLabel)
                .foregroundStyle(Bauspiel.Palette.grey)
            Text(words)
                .typeset(Bauspiel.Typography.body)
                .foregroundStyle(showCleaned ? Bauspiel.Palette.ink : Bauspiel.Palette.grey)
                .fixedSize(horizontal: false, vertical: true)
                .inItsOwnDirection(words)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Bauspiel.Palette.soft, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous))
    }

    // MARK: - Topic 2: Any App

    private var everywhereCards: some View {
        VStack(alignment: .leading, spacing: 32) {
            IOSKeyboardSetupCard()
            IOSQuickTriggersCard()
        }
    }

    // MARK: - Topic 3: Voice Notes and Playback

    private var playbackAndNotesCards: some View {
        VStack(alignment: .leading, spacing: 32) {
            IOSGuideCard(title: "Playback") {
                IOSGuideRow(
                    title: "Tap any word to hear it",
                    detail: "Every take keeps its recording. Open a take and tap any word to jump playback straight to that moment."
                )
                IOSGuideRow(
                    title: "Search your history and Spotlight",
                    detail: "Press search beside the record button to find any word you said. In Settings, you can also show your takes in Spotlight."
                )
            }

            IOSGuideCard(title: "Voice messages") {
                IOSGuideRow(
                    title: "Share from Telegram, WhatsApp, or Files",
                    detail: "Share any audio or video message to OpenRamble from another app’s Share sheet, or press more and choose Open Audio File."
                )
                IOSGuideRow(
                    title: "Offline speaker identification",
                    detail: "The 14 MB speaker model bundled with OpenRamble Voice separates different voices in multi-person recordings and voice notes on this iPhone."
                )
            }
        }
    }

    // MARK: - Topic 4: Rewrite, Snippets, and Mac

    private var rewriteAndMacCards: some View {
        VStack(alignment: .leading, spacing: 32) {
            IOSGuideCard(title: "Rewrite") {
                IOSGuideRow(
                    title: "Rewrite or summarize any take",
                    detail: "On iOS 26 with Apple Intelligence, open a take and choose Rewrite to clean up, turn into bullet points, draft a short email, translate, or summarize into decisions and action items."
                )
                IOSGuideRow(
                    title: "Restore with one tap",
                    detail: "Rewrites run strictly on this iPhone with zero cloud requests, and you can restore your original spoken words with one tap."
                )
            }

            IOSGuideCard(title: "Words and Mac") {
                IOSGuideRow(
                    title: "Words and voice snippets",
                    detail: "Teach custom names and spoken triggers in Settings, under Your Words. Sync them from your Mac offline with a QR code, an AirDrop file, or Continuity Handoff, or let the OpenRamble plugin in Antigravity, Claude, or Codex learn your names from your projects and show a QR code to scan."
                )
                IOSGuideRow(
                    title: "Continue a take on your Mac",
                    detail: "When you view a take on iPhone, local Apple Continuity Handoff lets you open it on your Mac over Bluetooth and peer-to-peer Wi-Fi with no cloud storage."
                )
            }
        }
    }

    // MARK: - Topic 5: Privacy

    private var privacyCards: some View {
        IOSGuideCard(title: "Zero cloud") {
            IOSGuideRow(
                title: "Everything stays on this iPhone",
                detail: "Speech recognition, speaker labels, snippets, and rewrites run on this iPhone. There is no account, no analytics, and no telemetry."
            )
            IOSGuideRow(
                title: "Local-only clipboard",
                detail: "When Copy Each Take is on, copied words stay on this iPhone only and are never sent to Universal Clipboard on other devices."
            )
            IOSGuideRow(
                title: "Excluded from iCloud Backup",
                detail: "Your takes, recordings, words, and models are kept out of iCloud Backup and are removed when you delete them or uninstall the app."
            )
        }
    }
}

/// How to turn on the keyboard, and why it asks for Full Access.
private struct IOSKeyboardSetupCard: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("The keyboard")
                .typeset(Bauspiel.Typography.heading)
                .foregroundStyle(Bauspiel.Palette.ink)
                .accessibilityAddTraits(.isHeader)

            Text("Dictate and insert voice snippets inside Messages, Telegram, WhatsApp, Mail, Safari, and Notes.")
                .typeset(Bauspiel.Typography.note)
                .foregroundStyle(Bauspiel.Palette.grey)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 12) {
                numberedStep(1, "Open Settings on this iPhone.")
                numberedStep(2, "Tap General, then Keyboard, then Keyboards.")
                numberedStep(3, "Tap Add New Keyboard and pick OpenRamble.")
                numberedStep(4, "Open OpenRamble in the list and turn on Allow Full Access.")
            }

            Text("Full Access lets the keyboard use the voice model and recent takes on this iPhone.")
                .typeset(Bauspiel.Typography.note)
                .foregroundStyle(Bauspiel.Palette.ink)
                .fixedSize(horizontal: false, vertical: true)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Bauspiel.Palette.soft, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous))

            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
            .buttonStyle(.soft)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func numberedStep(_ number: Int, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(number, format: .number)
                .typeset(Bauspiel.Typography.smallLabel)
                .foregroundStyle(Bauspiel.Palette.ink)
                .frame(width: 24, height: 24)
                .background(Bauspiel.Palette.soft, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous))
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 5 }
            Text(text)
                .typeset(Bauspiel.Typography.body)
                .foregroundStyle(Bauspiel.Palette.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Action button, Control Center, Dynamic Island, and Siri.
private struct IOSQuickTriggersCard: View {
    var body: some View {
        IOSGuideCard(title: "From anywhere") {
            IOSGuideRow(
                title: "Action button",
                detail: "Open iOS Settings, tap Action Button, choose Controls, and pick Dictate to start recording with one press."
            )
            IOSGuideRow(
                title: "Control Center and Lock Screen",
                detail: "Add the OpenRamble control to Control Center or your Lock Screen to start and stop takes without unlocking."
            )
            IOSGuideRow(
                title: "Dynamic Island and Lock Screen privacy",
                detail: "Live Activities show recording status and word count only. Your spoken words never appear on the Lock Screen."
            )
            IOSGuideRow(
                title: "Siri and Shortcuts",
                detail: "Use Siri to start dictation, or build a Shortcut that turns any audio file into text offline."
            )
        }
    }
}

/// A group of the guide: a short label as its heading, then its rows with
/// air between them. No card, no dividers.
private struct IOSGuideCard<Content: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title)
                .typeset(Bauspiel.Typography.heading)
                .foregroundStyle(Bauspiel.Palette.ink)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct IOSGuideRow: View {
    let title: LocalizedStringKey
    let detail: LocalizedStringKey

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .typeset(Bauspiel.Typography.label)
                .foregroundStyle(Bauspiel.Palette.ink)
                .fixedSize(horizontal: false, vertical: true)
            Text(detail)
                .typeset(Bauspiel.Typography.note)
                .foregroundStyle(Bauspiel.Palette.grey)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}
