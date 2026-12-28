import DictationCore
import SwiftUI

/// How far the better model for one language is. See `VoicePackController`.
enum LanguageModelState: Equatable {
    case off
    /// Switched on, and something else comes first. `isNext`: another extra model,
    /// or nothing any more. Otherwise Ramble's own.
    case waiting(isNext: Bool)
    case downloading(receivedBytes: Int64, totalBytes: Int64)
    case verifying
    /// `isManaged`: downloaded by Ramble, and not put there by hand.
    case on(isManaged: Bool)
    /// It is here and can't be used. With why it could not be fetched again.
    case damaged(String?)
    case failed(String)
    case removing
}

/// What the row for one language says: a name, a sentence, and a switch. On
/// downloads the model and uses it, off takes it from the Mac again.
struct LanguageModelRowPlan: Equatable {
    let title: String
    let hint: String
    /// Said before anything is downloaded.
    let size: String?
    let progress: Double?
    let progressLabel: String?
    let isOn: Bool
    let canSwitch: Bool
    /// Off deletes a file that took minutes to come.
    let asksBeforeOff: Bool
    let canRetry: Bool
    let isProblem: Bool

    /// `isFirstStart`: one short sentence.
    init(_ language: SecondEar.Language, _ state: LanguageModelState, megabytes: Int, isFirstStart: Bool = false) {
        title = SecondEarWords.title(for: [language])
        let whatItDoes = switch language {
        case .english where isFirstStart: SecondEarWords.englishInOneLine
        case .russian where isFirstStart: SecondEarWords.inOneLine
        case .english: SecondEarWords.writesEnglish
        case .russian: SecondEarWords.whatItDoes
        }
        var hint = whatItDoes, size: String?, progress: Double?, label: String?
        var isOn = true, canSwitch = true, asksBeforeOff = false, canRetry = false, isProblem = false
        switch state {
        case .off:
            isOn = false
            size = L10n.mac("%@ MB", String(megabytes))
        case let .waiting(isNext):
            if !isNext { hint = L10n.tr("Available once the model has downloaded.") }
            progress = 0
            label = L10n.tr("%@ of %@ MB", "0", String(megabytes))
        case let .downloading(received, total):
            hint = L10n.tr("Dictation keeps working while it downloads.")
            progress = total > 0 ? min(1, max(0, Double(received) / Double(total))) : 0
            label = L10n.tr(
                "%@ of %@ MB", String(VoiceBundleSummary.megabytes(received)), String(VoiceBundleSummary.megabytes(total))
            )
        case .verifying:
            hint = L10n.tr("Verifying download")
        case let .on(isManaged):
            canSwitch = isManaged
            asksBeforeOff = true
        case let .damaged(reason):
            hint = "\(reason ?? L10n.tr("The model is damaged or incomplete. Download it again.")) \(L10n.tr("Dictation keeps working without it."))"
            asksBeforeOff = true
            canRetry = true
            isProblem = true
        case let .failed(reason):
            hint = "\(reason) \(L10n.tr("Dictation keeps working without it."))"
            size = L10n.mac("%@ MB", String(megabytes))
            isOn = false
            isProblem = true
        case .removing:
            isOn = false
        }
        self.hint = hint
        self.size = size
        self.progress = progress
        progressLabel = label
        self.isOn = isOn
        self.canSwitch = canSwitch
        self.asksBeforeOff = asksBeforeOff
        self.canRetry = canRetry
        self.isProblem = isProblem
    }
}

/// The switch with what belongs beside it: how big the model is, and how far.
struct LanguageModelSwitch: View {
    var state: AppState
    let language: SecondEar.Language
    @State private var asksToRemove = false

    var body: some View {
        let plan = state.modelPlan(for: language)
        HStack(spacing: 12) {
            if let progress = plan.progress {
                RowProgress(name: plan.title, fraction: progress, label: plan.progressLabel)
            } else if let size = plan.size {
                RowFact(size)
            }
            if plan.canRetry {
                Button(L10n.tr("Try again")) { state.switchOnModel(for: language) }
                    .buttonStyle(.pill)
            }
            Toggle(plan.title, isOn: Binding(get: { plan.isOn }, set: { turn($0, plan) }))
                .toggleStyle(BlockSwitchStyle())
                .accessibilityHint([plan.size, plan.hint].compactMap(\.self).joined(separator: ". "))
                .disabled(!plan.canSwitch)
        }
        .confirmationDialog(plan.title, isPresented: $asksToRemove, titleVisibility: .visible) {
            Button(L10n.tr("Remove"), role: .destructive) { state.voicePack.switchOff(language) }
            Button(L10n.tr("Cancel"), role: .cancel) {}
        } message: {
            Text(L10n.mac(
                "Dictation keeps working without it. Getting it back is another %@ MB over the network.",
                String(state.voicePack.megabytes(for: language))
            ))
        }
    }

    private func turn(_ on: Bool, _ plan: LanguageModelRowPlan) {
        if on {
            state.switchOnModel(for: language)
        } else if plan.asksBeforeOff {
            asksToRemove = true
        } else {
            state.voicePack.switchOff(language)
        }
    }
}

/// The same as a row of Settings.
struct LanguageModelRow: View {
    var state: AppState
    let language: SecondEar.Language

    var body: some View {
        let plan = state.modelPlan(for: language)
        SettingRow(title: plan.title, hint: plan.hint) {
            LanguageModelSwitch(state: state, language: language)
        }
        .saysAloud(plan.isProblem ? plan.hint : nil)
    }
}

extension AppState {
    func modelPlan(for language: SecondEar.Language, isFirstStart: Bool = false) -> LanguageModelRowPlan {
        LanguageModelRowPlan(
            language, voicePack.model(for: language), megabytes: voicePack.megabytes(for: language),
            isFirstStart: isFirstStart
        )
    }
}
