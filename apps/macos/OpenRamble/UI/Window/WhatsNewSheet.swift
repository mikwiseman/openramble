import DictationAudio
import DictationCore
import Observation
import SwiftUI

/// One calm Home card shown once per release milestone to updating users.
/// Never auto-dismissed on a timer: persists `lastSeenReleaseMilestone` only
/// when the person explicitly dismisses it or goes where it leads.
struct WhatsNewCard: View {
    var state: AppState
    let window: WindowModel

    var body: some View {
        // One row, so that the button stays in sight in a small window, however
        // long the sentence is.
        HStack(spacing: 14) {
            Text(WhatsNew.Feature.smallWindow.summary())
                .written(WindowType.lead)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(L10n.tr("Settings…"), action: openSettings)
                .buttonStyle(.pill(.ink))
                .fixedSize()
            Button(action: state.dismissWhatsNewCard) {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .medium))
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.pill(.quiet, height: 28, round: true))
            .accessibilityLabel(L10n.tr("Dismiss"))
            .help(L10n.tr("Dismiss"))
        }
        .padding(EdgeInsets(top: 14, leading: 20, bottom: 14, trailing: 14))
        .modifier(Pane())
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.mac("What’s New in Ramble"))
    }

    func openSettings() {
        state.markWhatsNewSeen()
        window.carryOut(.setting(.windowSize))
    }
}

/// What is new, a line for each thing this Mac can do, and most of them can be tried
/// right there. Permanently reopenable from Help → What's New in Ramble.
struct WhatsNewSheet: View {
    enum RecordDryRunMode: String, CaseIterable, Hashable {
        case voiceNote
        case meeting

        var title: String {
            switch self {
            case .voiceNote: L10n.tr("Voice note")
            case .meeting: L10n.mac("Meeting or call")
            }
        }

        /// With Voice Lock on, a voice note writes down one person. A group is
        /// shown where to change that. Nothing changes by itself.
        func speakerSettings(onlyMe: Bool) -> WindowRequest? {
            self == .voiceNote && onlyMe ? .setting(.whoIsHeard) : nil
        }

        static func modes(hasSystemAudio: Bool) -> [Self] {
            hasSystemAudio ? [.voiceNote, .meeting] : [.voiceNote]
        }

        /// Where Settings… opens: speaker choice for the group hint, Permissions
        /// when Mac sound needs attention, otherwise Recordings.
        func settingsDestination(onlyMe: Bool, systemAudio: SystemAudioPermissionMode) -> WindowRequest {
            if let speakers = speakerSettings(onlyMe: onlyMe) { return speakers }
            if PermissionsPlan.needsPerson(systemAudio) { return .setting(.permissions) }
            return .settings(.recordings)
        }

        /// Separate Permissions link when Settings… is already claimed by the group hint.
        func permissionsSettings(onlyMe: Bool, systemAudio: SystemAudioPermissionMode) -> WindowRequest? {
            guard PermissionsPlan.needsPerson(systemAudio), speakerSettings(onlyMe: onlyMe) != nil else { return nil }
            return .setting(.permissions)
        }
    }

    var state: AppState
    let window: WindowModel
    /// Optional pre-expanded demo for deterministic preview/screenshot verification.
    var initialExpandedDemo: WhatsNew.Feature? = nil
    var initialDryRunMode: RecordDryRunMode = .voiceNote

    @State private var expandedDemo: WhatsNew.Feature?
    @State private var dryRunMode = RecordDryRunMode.voiceNote
    @State private var cafeDemo = WhatsNewCafeDemo()
    @State private var rowsHeight: CGFloat = 0
    /// Three things are read. More of them are there for whoever wants them.
    @State private var showsAll = false
    private static let atFirst = 3
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        let all = state.whatsNewFeatures
        let features = showsAll ? all : Array(all.prefix(Self.atFirst))
        VStack(alignment: .leading, spacing: 0) {
            Text(L10n.mac("What’s New in Ramble"))
                .written(WindowType.title)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            rows(features)
                .padding(.top, 12)
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                if features.count < all.count {
                    Button(L10n.tr("More")) {
                        withAnimation(still ? nil : Bauspiel.Motion.slide) { showsAll = true }
                    }
                    .buttonStyle(.pill(.quiet))
                }
                Button(L10n.tr("Done")) { close() }
                    .buttonStyle(.pill(.ink))
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 20)
        }
        .calmSheet(width: 580)
        .onAppear {
            state.markWhatsNewSeen()
            guard expandedDemo == nil, let initialExpandedDemo else { return }
            showsAll = !all.prefix(Self.atFirst).contains(initialExpandedDemo)
            expandedDemo = initialExpandedDemo
            dryRunMode = initialDryRunMode
        }
        .onDisappear {
            cafeDemo.stop()
        }
        .onExitCommand { close() }
        .followingInterfaceLanguage()
    }

    // MARK: - The rows

    /// They scroll only where the sheet would be higher than a small screen.
    private func rows(_ features: [WhatsNew.Feature]) -> some View {
        let guess = CGFloat(features.count) * 76 + (expandedDemo == nil ? 0 : 210)
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(features) { feature in
                        if feature != features.first { Hairline() }
                        row(feature).id(feature)
                    }
                }
                // Room for the ring around the button that has the keys.
                .padding(.horizontal, 4)
                .onGeometryChange(for: CGFloat.self, of: \.size.height) { measured in
                    guard measured > 0, abs(measured - rowsHeight) > 0.5 else { return }
                    rowsHeight = measured
                }
            }
            .frame(height: min(500, max(60, rowsHeight > 0 ? rowsHeight : guess)))
            .scrollBounceBehavior(.basedOnSize)
            // Each row has as much air over it and under it.
            .fadesAtItsEnds(over: 12, under: 14)
            .onChange(of: expandedDemo) { _, active in
                guard let active else { return }
                withAnimation(still ? nil : Bauspiel.Motion.slide) {
                    proxy.scrollTo(active, anchor: .bottom)
                }
            }
        }
        .padding(.horizontal, -4)
    }

    private func row(_ feature: WhatsNew.Feature) -> some View {
        let isExpanded = expandedDemo == feature
        let isLive = feature == .cafeVoiceLock && cafeDemo.phase == .listening
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                Image(systemName: feature.symbol)
                    .font(.system(size: 16, weight: .regular))
                    .foregroundStyle(isLive ? Bauspiel.Palette.live : Bauspiel.Palette.ink)
                    .frame(width: Self.symbolWidth)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    FlowRow(spacing: 8, lineSpacing: 4) {
                        Text(feature.title(hasSystemAudio: state.systemAudioMode == .enabled))
                            .written(WindowType.textStrong)
                        if let badge = feature.shortcutBadge() {
                            shortcutChip(badge)
                        }
                    }
                    Text(feature.summary(hasSystemAudio: state.systemAudioMode == .enabled))
                        .written(WindowType.small, Bauspiel.Palette.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let plan = feature.model.map({ state.modelPlan(for: $0) }), plan.isProblem {
                        Text(plan.hint)
                            .written(WindowType.small)
                            .fixedSize(horizontal: false, vertical: true)
                            .saysAloud(plan.hint)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let language = feature.model {
                    LanguageModelSwitch(state: state, language: language)
                } else {
                    Button(name(of: feature, isExpanded: isExpanded)) { trigger(feature) }
                    .buttonStyle(.pill(isExpanded ? .quiet : .soft))
                    .disabled(isActionBusy(for: feature))
                }
            }

            if isExpanded {
                expandedContent(for: feature)
                    .padding(.leading, Self.symbolWidth + 14)
            }
        }
        .padding(.vertical, 14)
        .accessibilityElement(children: .contain)
    }

    private func name(of feature: WhatsNew.Feature, isExpanded: Bool) -> String {
        if feature == .smallWindow { return L10n.tr("Settings…") }
        return isExpanded ? L10n.mac("Hide demo") : L10n.mac("Try it now")
    }

    private static let symbolWidth: CGFloat = 24

    private func shortcutChip(_ text: String) -> some View {
        Text(verbatim: text)
            .written(WindowType.tiny, Bauspiel.Palette.secondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Bauspiel.Palette.well, in: .capsule)
            // Keyboard shortcuts always read left-to-right, including in Hebrew.
            .environment(\.layoutDirection, .leftToRight)
    }

    static func whisperDestination(_ facts: AroundFacts) -> WindowRequest {
        guard facts.hearsYou else { return .setting(.permissions) }
        return facts.isReady ? .tryIt(.whisper) : .setting(.speechModel)
    }

    private func isActionBusy(for feature: WhatsNew.Feature) -> Bool {
        switch feature {
        case .cafeVoiceLock, .whisper:
            state.dictationState != .idle || state.meetingState != .idle
        case .voiceControls:
            state.dictationState != .idle || state.meetingState != .idle
        case .smallWindow, .englishModel, .russianModel, .voiceNoteVsMeeting:
            false
        }
    }

    // MARK: - Real working [Try it now] actions

    private func trigger(_ feature: WhatsNew.Feature) {
        if expandedDemo == feature {
            cafeDemo.stop()
            withAnimation(still ? nil : Bauspiel.Motion.slide) {
                expandedDemo = nil
            }
            return
        }

        switch feature {
        case .englishModel, .russianModel:
            break

        case .smallWindow:
            close(then: .setting(.windowSize))

        case .cafeVoiceLock:
            if canRunInlineCafeMix {
                withAnimation(still ? nil : Bauspiel.Motion.slide) {
                    expandedDemo = .cafeVoiceLock
                }
                if let existing = state.cafeVisit {
                    cafeDemo.show(existing)
                } else {
                    cafeDemo.start(with: state)
                }
            } else {
                close(then: .page(.teachVoice))
            }

        case .whisper:
            close(then: Self.whisperDestination(state.aroundFacts))

        case .voiceControls:
            close(then: .voiceControl)

        case .voiceNoteVsMeeting:
            cafeDemo.stop()
            withAnimation(still ? nil : Bauspiel.Motion.slide) {
                expandedDemo = .voiceNoteVsMeeting
            }
        }
    }

    private var canRunInlineCafeMix: Bool {
        state.knowsVoice && state.diarizationModelState.isReady && state.modelState.isReady
            && state.microphoneGranted && L10n.shared.language != .hebrew
    }

    private func close(then request: WindowRequest? = nil) {
        cafeDemo.stop()
        if let request {
            window.pendingAfterWhatsNew = request
        }
        window.isWhatsNewPresented = false
        dismiss()
    }

    // MARK: - Expanded live demos

    /// Its buttons are quiet: the one dark button of the sheet is Done.
    @ViewBuilder
    private func expandedContent(for feature: WhatsNew.Feature) -> some View {
        switch feature {
        case .cafeVoiceLock:
            cafeInlineDemo
        case .voiceNoteVsMeeting:
            recordDryRunPanel
        case .smallWindow, .englishModel, .russianModel, .whisper, .voiceControls:
            EmptyView()
        }
    }

    @ViewBuilder
    private var cafeInlineDemo: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch cafeDemo.phase {
            case .idle:
                Text(L10n.mac("Read this line aloud, then press Stop to hear the café mix."))
                    .written(WindowType.small, Bauspiel.Palette.secondary)
                Text(verbatim: VoiceTeachingStep.spoken.line(at: 0))
                    .written(WindowType.lead)
                    .fixedSize(horizontal: false, vertical: true)
                Button(L10n.tr("Start")) { cafeDemo.start(with: state) }
                    .buttonStyle(.pill(.soft))

            case .listening:
                HStack(spacing: 8) {
                    Circle()
                        .fill(Bauspiel.Palette.live)
                        .frame(width: 8, height: 8)
                        .accessibilityHidden(true)
                    Text(L10n.tr("Listening"))
                        .written(WindowType.smallStrong)
                }
                Text(verbatim: VoiceTeachingStep.spoken.line(at: 0))
                    .written(WindowType.lead)
                    .fixedSize(horizontal: false, vertical: true)
                FlowRow(spacing: 8, lineSpacing: 8) {
                    Button(L10n.tr("Stop")) { cafeDemo.finish() }
                        .buttonStyle(.pill(.soft))
                    Button(L10n.tr("Cancel")) {
                        cafeDemo.stop()
                        expandedDemo = nil
                    }
                    .buttonStyle(.pill(.quiet))
                }

            case .mixing:
                HStack(spacing: 10) {
                    WritingSign()
                    Text(L10n.mac("Mixing with the café…"))
                        .written(WindowType.small, Bauspiel.Palette.secondary)
                }

            case .tooShort:
                Text(L10n.mac("Speak for about 4 seconds so the café mix can run."))
                    .written(WindowType.small, Bauspiel.Palette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                FlowRow(spacing: 8, lineSpacing: 8) {
                    Button(L10n.tr("Try again")) { cafeDemo.start(with: state) }
                        .buttonStyle(.pill(.soft))
                    Button(L10n.mac("My voice")) { close(then: .page(.teachVoice)) }
                        .buttonStyle(.pill(.quiet))
                }

            case .failed:
                Text(L10n.tr("Ramble can’t tell your voice from others now. Look at “My voice” in Settings."))
                    .written(WindowType.small, Bauspiel.Palette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                FlowRow(spacing: 8, lineSpacing: 8) {
                    Button(L10n.tr("Try again")) { cafeDemo.start(with: state) }
                        .buttonStyle(.pill(.soft))
                    Button(L10n.tr("Settings…")) { close(then: .setting(.voice)) }
                        .buttonStyle(.pill(.quiet))
                    Button(L10n.mac("My voice")) { close(then: .page(.teachVoice)) }
                        .buttonStyle(.pill(.quiet))
                }

            case let .result(visit):
                VStack(alignment: .leading, spacing: 8) {
                    Text(verbatim: visit.withVoice)
                        .written(WindowType.lead)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    if let other = visit.other {
                        Text(other.title)
                            .written(WindowType.tiny, Bauspiel.Palette.caption)
                        if !other.text.isEmpty {
                            Text(verbatim: other.text)
                                .written(WindowType.small, Bauspiel.Palette.secondary)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }

                FlowRow(spacing: 8, lineSpacing: 8) {
                    if !visit.sound.isEmpty {
                        Button(cafeDemo.player.isPlaying ? L10n.tr("Pause") : L10n.tr("Play")) {
                            cafeDemo.player.toggle(visit.sound)
                        }
                        .buttonStyle(.pill(.soft))
                    }
                    Button(L10n.tr("Try again")) { cafeDemo.start(with: state) }
                        .buttonStyle(.pill(.quiet))
                    Button(L10n.mac("My voice")) { close(then: .page(.teachVoice)) }
                        .buttonStyle(.pill(.quiet))
                }
            }
        }
    }

    private var recordDryRunPanel: some View {
        let modes = RecordDryRunMode.modes(hasSystemAudio: state.systemAudioMode == .enabled)
        let activeMode = modes.contains(dryRunMode) ? dryRunMode : .voiceNote
        let shortcut = WhatsNew.Feature.isolatedShortcut("⌘N", language: L10n.shared.language)
        return VStack(alignment: .leading, spacing: 12) {
            if modes.count > 1 {
                TextTabs(
                    name: L10n.mac("Voice note or meeting"),
                    options: modes,
                    choice: activeMode,
                    role: WindowType.small,
                    title: { $0.title },
                    choose: { dryRunMode = $0 }
                )
            }
            VStack(alignment: .leading, spacing: 8) {
                dryRunRow(
                    label: L10n.mac("Recorded"),
                    value: activeMode == .voiceNote
                        ? L10n.mac("Your microphone only")
                        : L10n.mac("Your microphone and this Mac’s sound")
                )
                Hairline()
                dryRunRow(
                    label: L10n.mac("How to start"),
                    value: activeMode == .voiceNote
                        ? L10n.mac("Press %@ or click Record. Starts right away.", shortcut)
                        : L10n.mac("Click the arrow beside Record, then “%@”.", L10n.mac("With this Mac’s sound"))
                )
            }

            let speakers = activeMode.speakerSettings(onlyMe: state.isVoiceLockActive)
            let permissions = activeMode.permissionsSettings(
                onlyMe: state.isVoiceLockActive,
                systemAudio: state.systemAudioPermission
            )
            let settingsTarget = activeMode.settingsDestination(
                onlyMe: state.isVoiceLockActive,
                systemAudio: state.systemAudioPermission
            )
            if speakers != nil {
                Text(L10n.mac("For a group, turn off “%@” first.", Setting.whoIsHeard.title))
                    .written(WindowType.small, Bauspiel.Palette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if PermissionsPlan.needsPerson(state.systemAudioPermission) {
                Text(PermissionStatus.systemAudio(mode: state.systemAudioPermission).detail)
                    .written(WindowType.small, Bauspiel.Palette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            FlowRow(spacing: 8, lineSpacing: 8) {
                if activeMode == .voiceNote {
                    Button(L10n.mac("Start voice note")) {
                        close()
                        state.startNewRecording()
                    }
                    .buttonStyle(.pill(.soft))
                    .disabled(state.meetingState != .idle)
                } else {
                    Button(L10n.mac("Start meeting recording")) {
                        close()
                        state.startRecording()
                    }
                    .buttonStyle(.pill(.soft))
                    .disabled(state.meetingState != .idle)
                }
                if let permissions {
                    Button(Setting.permissions.title) {
                        close(then: permissions)
                    }
                    .buttonStyle(.pill(.quiet))
                }
                Button(L10n.tr("Settings…")) {
                    close(then: settingsTarget)
                }
                .buttonStyle(.pill(.quiet))
            }
        }
    }

    private func dryRunRow(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .written(WindowType.tiny, Bauspiel.Palette.caption)
            Text(value)
                .written(WindowType.small)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Runs the real 1-line Café Voice Lock mix inside `WhatsNewSheet`.
@MainActor
@Observable
final class WhatsNewCafeDemo {
    enum Phase: Equatable {
        case idle
        case listening
        case mixing
        case tooShort
        case failed
        case result(CafeVisit)
    }

    private(set) var phase = Phase.idle
    var loudness: Double { capture?.loudness ?? 0 }
    let player = CafePlayer()
    @ObservationIgnored private var capture: LocalDemoAudioCapture?
    @ObservationIgnored private var task: Task<Void, Never>?

    func show(_ visit: CafeVisit) {
        stop()
        phase = .result(visit)
    }

    func start(with state: AppState) {
        stop()
        let source = MicrophoneAudioSource(preferredInputDeviceID: state.preferredInputDeviceID)
        let mic = LocalDemoAudioCapture(source: source, maxSeconds: 7)
        capture = mic
        phase = .listening
        task = Task { @MainActor [weak self, weak state] in
            let samples = await mic.listen { Permissions.microphoneCaptureState.isGranted }
            guard let self, let state, !Task.isCancelled else { return }
            self.capture = nil
            await self.mix(samples, with: state)
        }
    }

    func mix(_ samples: [Float], with state: AppState) async {
        guard samples.count >= 48_000 else {
            phase = .tooShort
            return
        }
        phase = .mixing
        switch await state.cafeOutcome(around: samples) {
        case let .visit(visit) where !Task.isCancelled:
            phase = .result(visit)
        case .tooShort where !Task.isCancelled:
            phase = .tooShort
        case .unavailable where !Task.isCancelled:
            phase = .failed
        case .visit, .tooShort, .unavailable:
            break
        }
    }

    func finish() {
        capture?.finish()
    }

    func stop() {
        task?.cancel()
        task = nil
        capture?.cancel()
        capture = nil
        player.stop()
        phase = .idle
    }
}
