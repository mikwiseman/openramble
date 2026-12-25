import DictationCore
import LocalASR
import SwiftUI

/// What the person answered with "Not now", by its key in the app's settings.
private enum PutAway {
    static let keptAudio = "homeKeptAudioPutAway"
    static let failedModel = "homeFailedModelPutAway"
    static let secondEars = "homeSecondEarsPutAway"

    /// The languages in the value of `secondEars`, "russian,english".
    static func languages(_ value: String) -> Set<SecondEar.Language> {
        Set(value.split(separator: ",").compactMap { SecondEar.Language(rawValue: String($0)) })
    }

    static func adding(_ languages: [SecondEar.Language], to value: String) -> String {
        self.languages(value).union(languages).map(\.rawValue).sorted().joined(separator: ",")
    }
}

/// Watches everything that can need the person and keeps the one thing that
/// does. A download changes its numbers many times a second: only this empty
/// view asks again then, and the page is told when the need is another one.
struct NeedWatch: View {
    var state: AppState
    @Binding var need: HomeNeed?
    /// The date of the newest kept dictation at the last "Not now", in seconds.
    /// 0 until then.
    @AppStorage(PutAway.keptAudio) private var keptAudioPutAway = 0.0
    /// The model whose failed download was put away.
    @AppStorage(PutAway.failedModel) private var failedModel = ""
    @AppStorage(PutAway.secondEars) private var secondEarsPutAway = ""
    @State private var knows = false
    @State private var lasts = false

    var body: some View {
        let next = HomeNeed.first(facts)
        Color.clear
            .onChange(of: isTime(for: next) ? next : nil, initial: true) { _, now in need = now }
            .task {
                try? await Task.sleep(for: .milliseconds(500))
                knows = true
            }
            .task(id: next == .preparing) {
                lasts = false
                guard next == .preparing else { return }
                try? await Task.sleep(for: .milliseconds(1_500))
                if !Task.isCancelled { lasts = true }
            }
            .accessibilityHidden(true)
    }

    private func isTime(for need: HomeNeed?) -> Bool {
        switch need?.patience {
        case .untilRambleKnows: knows
        case .aMoment: lasts
        case .atOnce, nil: true
        }
    }

    private var facts: HomeNeed.Facts {
        var facts = HomeNeed.Facts()
        facts.hearsMicrophone = state.microphoneGranted
        facts.isMicrophoneRefused = state.microphoneRefused
        facts.mayType = state.accessibilityGranted
        facts.hasSpeechModel = state.modelState.isReady
        facts.isPreparing = state.isPreparingEngine && !state.isDictationReady
        facts.holdsDictationsBack = state.isVoiceLockActive && state.isDiarizationModelAvailable
            && !state.diarizationModelState.isReady
        facts.hasWaitingWords = state.waitingWords != nil
        facts.interrupted = state.pendingRecoveryDrafts.first?.id
        facts.keptAudio = state.recoveredRecordingCount
        facts.keptAudioNewest = state.newestRecoveredRecording
        if keptAudioPutAway > 0 {
            facts.keptAudioPutAway = Date(timeIntervalSinceReferenceDate: keptAudioPutAway)
        }
        facts.isKeepingOff = state.recordingRecoveryStorageFaulted
        facts.betterModel = HomeNeed.BetterModel(state.upgradeState, isOffered: state.isVoiceUpgradeOfferPresented)
        if facts.betterModel == .failed, failedModel == state.availableUpgradeName { facts.betterModel = nil }
        facts.secondEars = HomeNeed.SecondEarNeed(
            state.secondEars.states, offered: state.secondEars.offered,
            putAway: PutAway.languages(secondEarsPutAway), checksWordsTwice: state.checksWordsTwice
        )
        return facts
    }
}

/// The one card on Home: what is wrong or waiting, in a sentence, and the
/// button that helps.
struct NeedCard: View {
    var state: AppState
    let need: HomeNeed

    var body: some View {
        Group {
            switch need {
            case let .microphone(isRefused): MicrophoneNeed(state: state, isRefused: isRefused)
            case .typing: TypingNeed(state: state)
            case .speechModel: SpeechModelNeed(state: state)
            case .preparing: PreparingNeed(state: state)
            case .voiceModel: VoiceModelNeed(state: state)
            case .waitingWords: WaitingNeed(state: state)
            case let .interrupted(id): InterruptedNeed(state: state, id: id)
            case .keptAudio, .keepingIsOff: KeptAudioNeed(state: state)
            case .betterModel: BetterModelNeed(state: state)
            case let .secondEars(need): SecondEarsNeed(ears: state.secondEars, need: need)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(EdgeInsets(top: 20, leading: 24, bottom: 18, trailing: 20))
        .background(Bauspiel.Palette.well, in: .rect(cornerRadius: 24, style: .continuous))
        .frame(maxWidth: 620, alignment: .leading)
        .accessibilityElement(children: .contain)
    }
}

/// The parts of every card: a quiet line that says what this is, the words, how
/// far it is, and what can be done.
private struct HomeCard<Buttons: View>: View {
    var about: String?
    let words: String
    var note: String?
    var isNoteUrgent = false
    /// So many lines of the words, or all of them.
    var lines: Int?
    var progress: Double?
    var progressLabel: String?
    /// While Ramble works by itself there is nothing to press.
    var hasButtons = true
    @ViewBuilder let buttons: () -> Buttons

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let about {
                Text(about).written(WindowType.small, Bauspiel.Palette.secondary)
            }
            Text(words)
                .written(WindowType.wordsLong)
                .lineLimit(lines)
                .textSelection(.enabled)
            if let progress {
                HStack(spacing: 12) {
                    BlockProgress(fraction: progress)
                    if let progressLabel {
                        Text(progressLabel).written(WindowType.small, Bauspiel.Palette.secondary).monospacedDigit()
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(words)
                .accessibilityValue(progressLabel ?? progress.formatted(.percent.precision(.fractionLength(0))))
            }
            if let note {
                Text(note).written(WindowType.small, isNoteUrgent ? Bauspiel.Palette.danger : Bauspiel.Palette.secondary)
            }
            if hasButtons {
                FlowRow(spacing: 8, lineSpacing: 8) { buttons() }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - What keeps dictation from working

private struct MicrophoneNeed: View {
    var state: AppState
    let isRefused: Bool

    var body: some View {
        HomeCard(words: isRefused
            ? L10n.tr("The microphone is off for Ramble.")
            : L10n.tr("Allow the microphone so Ramble can hear you.")
        ) {
            if isRefused {
                Button(L10n.tr("Open System Settings")) { state.openMicrophoneSettings() }.buttonStyle(.pill(.ink))
            } else {
                Button(L10n.tr("Allow")) { state.requestMicrophone() }.buttonStyle(.pill(.ink))
            }
        }
    }
}

private struct TypingNeed: View {
    var state: AppState
    @State private var asksToRepair = false

    var body: some View {
        let status = PermissionStatus.accessibility(
            state: state.accessibilityState, detail: L10n.tr("Allow Accessibility so your words can land.")
        )
        let offersRepair = AccessibilityRepairLink.isShown(
            state: state.accessibilityState, returnedWithoutGrant: state.accessibilityReturnedWithoutGrant
        )
        HomeCard(words: status.detail, hasButtons: status.actionTitle != nil) {
            if let title = status.actionTitle {
                Button(title, action: act).buttonStyle(.pill(.ink))
            }
            if offersRepair {
                Button(L10n.tr("Already on? Repair")) { asksToRepair = true }
                    .buttonStyle(.pill(.quiet))
                    // A repair starts Ramble again, and a download with it.
                    .disabled(!AccessibilityRepairLink.isEnabled(modelState: state.modelState))
                    .accessibilityHint(L10n.tr("Removes Ramble’s old Accessibility entry and relaunches the app."))
            }
        }
        .confirmationDialog(
            L10n.tr("Repair Accessibility access?"), isPresented: $asksToRepair, titleVisibility: .visible
        ) {
            Button(L10n.tr("Reset Ramble’s access and relaunch"), role: .destructive) { state.repairAccessibility() }
            Button(L10n.tr("Cancel"), role: .cancel) {}
        } message: {
            Text(L10n.tr("macOS will remove only Ramble’s Accessibility entries. After the relaunch you will need to grant access again."))
        }
    }

    private func act() {
        switch state.accessibilityState {
        case .denied: state.requestAccessibility()
        case .waitingForSettings: state.openAccessibilitySettings()
        case .failed: asksToRepair = true
        case .repairing, .granted: break
        }
    }
}

private struct SpeechModelNeed: View {
    var state: AppState

    var body: some View {
        let status = ModelStatus.make(
            state: state.modelState, place: .onboarding, downloadMegabytes: state.remainingDownloadMegabytes
        )
        // Before the download the card says what it is for, not what is not
        // there.
        let isMissing = state.modelState == .notInstalled
        HomeCard(
            words: isMissing ? L10n.tr("Download the speech model to start dictating.") : status.title,
            note: status.detail,
            progress: status.progress,
            progressLabel: status.progressLabel,
            hasButtons: !status.actions.isEmpty
        ) {
            ForEach(status.actions, id: \.self) { action in
                switch action {
                case .cancel:
                    Button(status.title(for: action)) { state.cancelModelInstall() }.buttonStyle(.pill(.quiet))
                default:
                    Button(status.title(for: action)) { state.installModel() }.buttonStyle(.pill(.ink))
                }
            }
        }
    }
}

private struct PreparingNeed: View {
    var state: AppState

    var body: some View {
        let status = ModelStatus.make(
            state: state.modelState,
            preparation: state.enginePreparation,
            place: .onboarding,
            isEngineReady: state.isEngineReady,
            isPreparingEngine: state.isPreparingEngine
        )
        HomeCard(
            words: status.title, note: status.detail, progress: status.progress,
            progressLabel: status.progressLabel, hasButtons: false
        ) { EmptyView() }
    }
}

private struct VoiceModelNeed: View {
    var state: AppState

    var body: some View {
        if let model = ModelStatus.speakerSupplement(
            for: state.diarizationModelState, megabytes: max(1, state.diarizationModelMegabytes)
        ) {
            HomeCard(
                words: model.title, note: whereDictationsWait, progress: model.progress,
                progressLabel: model.progressLabel, hasButtons: model.actionTitle != nil
            ) {
                if let title = model.actionTitle, let role = model.actionRole {
                    switch role {
                    case .install:
                        Button(title) { state.installDiarizationModel() }.buttonStyle(.pill(.ink))
                    case .cancel:
                        Button(title) { state.cancelDiarizationModelInstall() }.buttonStyle(.pill(.quiet))
                    }
                }
            }
        }
    }

    private var whereDictationsWait: String {
        state.historyRetention == .never
            ? L10n.tr("Until it is here, dictations wait under Recovered Recordings in the menu.")
            : L10n.mac("Until it is here, dictations wait in the list.")
    }
}

// MARK: - What was said and did not arrive

private struct WaitingNeed: View {
    var state: AppState

    var body: some View {
        if let waiting = state.waitingWords {
            HomeCard(
                about: waiting.reason(key: state.hotkey.shortTitle),
                words: state.coverHistoryText ? L10n.tr("Covered dictation") : waiting.words,
                note: waiting.note ?? waiting.lastingFix,
                isNoteUrgent: waiting.isKeptNowhereElse,
                lines: 4
            ) {
                Button(L10n.tr("Copy")) { state.copyLastDictation() }
                    .buttonStyle(.pill(waiting.isCopied ? .soft : .ink))
                if waiting.isCopied {
                    Button(L10n.tr("Dismiss")) { state.keepWaitingWordsForLater() }.buttonStyle(.pill(.quiet))
                } else if waiting.canKeepForLater {
                    Button(L10n.tr("Not now")) { state.keepWaitingWordsForLater() }
                        .buttonStyle(.pill(.quiet))
                        .accessibilityHint(L10n.mac("Keeps the words in Ramble"))
                }
            }
            // Words that were copied leave by themselves, but not from under
            // the eyes of somebody who reads them.
            .onHover { state.setWaitingHovered($0) }
            .onDisappear { state.setWaitingHovered(false) }
        }
    }
}

private struct InterruptedNeed: View {
    var state: AppState
    let id: UUID

    var body: some View {
        if let draft = state.pendingRecoveryDrafts.first(where: { $0.id == id }) {
            HomeCard(about: L10n.tr("Words from an unfinished dictation"), words: words(of: draft), lines: 4) {
                Button(L10n.tr("Restore")) { state.restoreRecoveryDraft(draft) }.buttonStyle(.pill(.ink))
                // Nothing else keeps these words.
                Button(L10n.tr("Delete"), role: .destructive) { state.dismissRecoveryDraft(draft) }
                    .buttonStyle(.pill(.quiet))
            }
        }
    }

    /// A draft without a word yet says when it was.
    private func words(of draft: CrashRecoveryDraft) -> String {
        let words = draft.partialTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        if words.isEmpty { return RecordingTime.moment(draft.startedAt) }
        return state.coverHistoryText ? L10n.tr("Covered dictation") : words
    }
}

private struct KeptAudioNeed: View {
    var state: AppState
    @AppStorage(PutAway.keptAudio) private var putAway = 0.0

    var body: some View {
        let isOff = state.recordingRecoveryStorageFaulted
        HomeCard(
            words: isOff
                ? L10n.tr("Keeping interrupted recordings is switched off")
                : L10n.tr("Unfinished dictations: %@", String(describing: state.recoveredRecordingCount)),
            note: isOff
                ? L10n.tr("The app could not record what is safe to delete, so it stops rather than guess about your voice data.")
                : state.historyRetention == .never
                    ? L10n.tr("Their audio was kept so nothing was lost. It is deleted within seven days.")
                    // They could not be put into the list. They wait here
                    // until that works, and nothing deletes them.
                    : nil
        ) {
            Button(L10n.tr("Show in Finder")) { state.revealRecoveredRecordings() }
                .buttonStyle(.pill(.ink))
                .accessibilityHint(L10n.tr("Opens the folder holding the kept audio"))
            if !isOff {
                Button(L10n.tr("Not now")) {
                    putAway = (state.newestRecoveredRecording ?? Date()).timeIntervalSinceReferenceDate
                }
                .buttonStyle(.pill(.quiet))
            }
        }
    }
}

// MARK: - What could be better

private struct BetterModelNeed: View {
    var state: AppState
    @AppStorage(PutAway.failedModel) private var failedModel = ""

    var body: some View {
        if let upgrade = state.upgradeState {
            let status = ModelStatus.upgrade(
                state: upgrade, downloadMegabytes: max(1, state.remainingDownloadMegabytes),
                modelName: state.availableUpgradeName
            )
            HomeCard(
                words: status.title, note: status.detail, progress: status.progress,
                progressLabel: status.progressLabel, hasButtons: !status.actions.isEmpty
            ) {
                ForEach(status.actions, id: \.self) { action in
                    switch action {
                    case .upgrade:
                        Button(status.title(for: action)) { state.startVoiceUpgradeFromOffer() }
                            .buttonStyle(.pill(.ink))
                        Button(L10n.tr("Not now")) { state.dismissVoiceUpgradeOffer() }.buttonStyle(.pill(.quiet))
                    case .cancel:
                        Button(status.title(for: action)) { state.cancelModelInstall() }.buttonStyle(.pill(.quiet))
                    default:
                        Button(status.title(for: action)) { state.installModel() }.buttonStyle(.pill(.ink))
                        Button(L10n.tr("Not now")) { failedModel = state.availableUpgradeName }
                            .buttonStyle(.pill(.quiet))
                    }
                }
            }
        }
    }
}

private struct SecondEarsNeed: View {
    let ears: SecondEars
    let need: HomeNeed.SecondEarNeed
    @AppStorage(PutAway.secondEars) private var putAway = ""

    var body: some View {
        switch need {
        case let .offered(languages):
            let megabytes = languages.reduce(0) { $0 + ears.megabytes(of: $1) }
            HomeCard(words: SecondEarWords.title(for: languages), note: SecondEarWords.whatItDoes) {
                Button(L10n.mac("Download · %@ MB", String(megabytes))) { languages.forEach { ears.install($0) } }
                    .buttonStyle(.pill(.ink))
                notNow(languages)
            }
        case let .onItsWay(language):
            let status = status(of: language)
            HomeCard(
                about: SecondEarWords.title(for: [language]), words: status.title, note: status.detail,
                progress: status.progress, progressLabel: status.progressLabel, hasButtons: !status.actions.isEmpty
            ) {
                Button(L10n.tr("Cancel download")) { ears.cancelInstall(language) }.buttonStyle(.pill(.quiet))
            }
        case let .failed(language):
            let status = status(of: language)
            HomeCard(about: SecondEarWords.title(for: [language]), words: status.title, note: status.detail) {
                if ears.canDownload(language) {
                    Button(L10n.tr("Try again")) { ears.install(language) }.buttonStyle(.pill(.ink))
                }
                notNow([language])
            }
        }
    }

    private func status(of language: SecondEar.Language) -> ModelStatus {
        ModelStatus.secondEar(
            state: ears.state(of: language), downloadMegabytes: ears.megabytes(of: language),
            canDownload: ears.canDownload(language)
        )
    }

    private func notNow(_ languages: [SecondEar.Language]) -> some View {
        Button(L10n.tr("Not now")) { putAway = PutAway.adding(languages, to: putAway) }.buttonStyle(.pill(.quiet))
    }
}
