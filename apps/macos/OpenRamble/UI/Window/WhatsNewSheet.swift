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
    var offer = WhatsNew.Offer.sheet

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 12) {
                Text(L10n.mac("What’s new"))
                    .written(WindowType.smallStrong, Bauspiel.Palette.secondary)
                Spacer(minLength: 4)
                Button(action: state.dismissWhatsNewCard) {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .medium))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.pill(.quiet, height: 28, round: true))
                .accessibilityLabel(L10n.tr("Dismiss"))
                .help(L10n.tr("Dismiss"))
            }
            switch offer {
            case .tryWhisper:
                HStack(spacing: 14) {
                    FaceView(.hushes) { 0 }
                    words([
                        L10n.mac("Whisper, and Ramble writes it."),
                        state.aroundFacts.readsLips ? L10n.mac("It can read your lips too.") : nil,
                    ].compactMap(\.self).joined(separator: " "))
                }
            case .sheet:
                words(WhatsNew.cardSummary(for: state.whatsNewFeatures))
            }
            FlowRow(spacing: 8, lineSpacing: 8) {
                switch offer {
                case .tryWhisper:
                    Button(L10n.mac("Try it")) { window.carryOut(.tryIt(.whisper)) }
                        .buttonStyle(.pill(.ink))
                case .sheet:
                    Button(L10n.mac("See what’s new")) { window.carryOut(.whatsNew) }
                        .buttonStyle(.pill(.ink))
                }
                Button(L10n.tr("Not now"), action: state.dismissWhatsNewCard)
                    .buttonStyle(.pill(.quiet))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(EdgeInsets(top: 20, leading: 24, bottom: 18, trailing: 20))
        .background(Bauspiel.Palette.well, in: .rect(cornerRadius: 24, style: .continuous))
        .frame(maxWidth: 620, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.mac("What’s New in Ramble"))
    }

    private func words(_ text: String) -> some View {
        Text(text)
            .written(WindowType.wordsLong)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Interactive What's New sheet with hardware-filtered release cards and real
/// local demonstrations. Permanently reopenable from Help → What's New in Ramble.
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
    @State private var cardsHeight: CGFloat = 0
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        let features = state.whatsNewFeatures
        let fallbackHeight: CGFloat = CGFloat(features.count) * 112 + (expandedDemo == nil ? 0 : 210)
        let scrollHeight = min(500, max(180, cardsHeight > 0 ? cardsHeight : fallbackHeight))
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, 28)
                .padding(.top, 26)
                .padding(.bottom, 16)

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(features) { feature in
                            featureCard(feature)
                                .id(feature)
                        }
                    }
                    .padding(.horizontal, 28)
                    .padding(.vertical, 2)
                    .onGeometryChange(for: CGFloat.self, of: \.size.height) { measured in
                        guard measured > 0, abs(measured - cardsHeight) > 0.5 else { return }
                        cardsHeight = measured
                    }
                }
                .frame(height: scrollHeight)
                .scrollBounceBehavior(.basedOnSize)
                .onChange(of: expandedDemo) { _, active in
                    guard let active else { return }
                    withAnimation(still ? nil : Bauspiel.Motion.slide) {
                        proxy.scrollTo(active, anchor: .bottom)
                    }
                }
            }

            Hairline()
                .padding(.top, 14)

            footer
                .padding(.horizontal, 28)
                .padding(.top, 14)
                .padding(.bottom, 22)
        }
        .frame(width: 580)
        .background(Bauspiel.Palette.sheet)
        .tint(Bauspiel.Palette.ink)
        .onAppear {
            state.markWhatsNewSeen()
            if expandedDemo == nil {
                expandedDemo = initialExpandedDemo
                dryRunMode = initialDryRunMode
            }
        }
        .onDisappear {
            cafeDemo.stop()
        }
        .onExitCommand { close() }
        .followingInterfaceLanguage()
    }

    // MARK: - Header & footer

    private var header: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.mac("What’s New in Ramble"))
                    .written(WindowType.title)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Text(L10n.mac("Every demo runs locally on this Mac."))
                    .written(WindowType.lead, Bauspiel.Palette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button(action: { close() }) {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .medium))
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.pill(.quiet, height: 28, round: true))
            .accessibilityLabel(L10n.tr("Done"))
            .help(L10n.tr("Done"))
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Text(L10n.mac("Find this anytime in the Help menu."))
                .written(WindowType.tiny, Bauspiel.Palette.caption)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button(L10n.tr("Done")) { close() }
                .buttonStyle(.pill(.ink))
                .keyboardShortcut(.defaultAction)
        }
    }

    // MARK: - Feature cards

    private func featureCard(_ feature: WhatsNew.Feature) -> some View {
        let isExpanded = expandedDemo == feature
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 14) {
                iconTile(symbol: feature.symbol, isLive: feature == .cafeVoiceLock && cafeDemo.phase == .listening)
                VStack(alignment: .leading, spacing: 4) {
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
                    Button(isExpanded ? L10n.mac("Hide demo") : L10n.mac("Try it now")) {
                        trigger(feature)
                    }
                    .buttonStyle(.pill(isExpanded ? .quiet : .soft))
                    .disabled(isActionBusy(for: feature))
                }
            }

            if isExpanded {
                Hairline()
                expandedContent(for: feature)
            }
        }
        .padding(16)
        .background(Bauspiel.Palette.well, in: .rect(cornerRadius: 16, style: .continuous))
        .overlay {
            if contrast == .increased {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Bauspiel.Palette.edge, lineWidth: Bauspiel.Line.contrastEdge)
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func iconTile(symbol: String, isLive: Bool) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Bauspiel.Palette.sheet)
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Bauspiel.Palette.hairline, lineWidth: 1)
                }
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(isLive ? Bauspiel.Palette.live : Bauspiel.Palette.ink)
        }
        .frame(width: 36, height: 36)
        .accessibilityHidden(true)
    }

    private func shortcutChip(_ text: String) -> some View {
        Text(verbatim: text)
            .written(WindowType.tiny, Bauspiel.Palette.secondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Bauspiel.Palette.sheet, in: .capsule)
            .overlay {
                Capsule().strokeBorder(Bauspiel.Palette.hairline, lineWidth: 1)
            }
            // Keyboard shortcuts always read left-to-right, including in Hebrew.
            .environment(\.layoutDirection, .leftToRight)
    }

    private func isActionBusy(for feature: WhatsNew.Feature) -> Bool {
        switch feature {
        case .cafeVoiceLock, .sleepingGooseWhisper:
            state.dictationState != .idle || state.meetingState != .idle
        case .voiceControls:
            state.dictationState != .idle || state.meetingState != .idle
        case .englishModel, .russianModel, .voiceNoteVsMeeting:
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

        case .sleepingGooseWhisper:
            if state.canTryWhisperOneLine {
                state.prepareWhisperOneLineCheck()
                close(then: .page(.game))
            } else {
                close(then: .setting(.speechModel))
            }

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

    @ViewBuilder
    private func expandedContent(for feature: WhatsNew.Feature) -> some View {
        switch feature {
        case .cafeVoiceLock:
            cafeInlineDemo
        case .voiceNoteVsMeeting:
            recordDryRunPanel
        case .englishModel, .russianModel, .sleepingGooseWhisper, .voiceControls:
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
                    .buttonStyle(.pill(.ink))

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
                        .buttonStyle(.pill(.ink))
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
                        .buttonStyle(.pill(.ink))
                    Button(L10n.mac("Open Voice Lock")) { close(then: .page(.teachVoice)) }
                        .buttonStyle(.pill(.soft))
                }

            case .failed:
                Text(L10n.tr("Ramble can’t tell your voice from others now. Look at “My voice” in Settings."))
                    .written(WindowType.small, Bauspiel.Palette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                FlowRow(spacing: 8, lineSpacing: 8) {
                    Button(L10n.tr("Try again")) { cafeDemo.start(with: state) }
                        .buttonStyle(.pill(.ink))
                    Button(L10n.tr("Settings…")) { close(then: .setting(.voice)) }
                        .buttonStyle(.pill(.soft))
                    Button(L10n.mac("Open Voice Lock")) { close(then: .page(.teachVoice)) }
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
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Bauspiel.Palette.sheet, in: .rect(cornerRadius: 12, style: .continuous))

                FlowRow(spacing: 8, lineSpacing: 8) {
                    if !visit.sound.isEmpty {
                        Button(cafeDemo.player.isPlaying ? L10n.tr("Pause") : L10n.tr("Play")) {
                            cafeDemo.player.toggle(visit.sound)
                        }
                        .buttonStyle(.pill(.ink))
                    }
                    Button(L10n.tr("Try again")) { cafeDemo.start(with: state) }
                        .buttonStyle(.pill(.soft))
                    Button(L10n.mac("Open Voice Lock")) { close(then: .page(.teachVoice)) }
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
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Bauspiel.Palette.sheet, in: .rect(cornerRadius: 12, style: .continuous))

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
                Text(L10n.mac("For a group, first choose “%@”.", HearsChoice.everyone.title()))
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
                    .buttonStyle(.pill(.ink))
                    .disabled(state.meetingState != .idle)
                } else {
                    Button(L10n.mac("Start meeting recording")) {
                        close()
                        state.startRecording()
                    }
                    .buttonStyle(.pill(.ink))
                    .disabled(state.meetingState != .idle)
                }
                if let permissions {
                    Button(Setting.permissions.title) {
                        close(then: permissions)
                    }
                    .buttonStyle(.pill(.soft))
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
