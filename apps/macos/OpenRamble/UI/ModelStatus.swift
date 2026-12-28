import Foundation
import LocalASR

/// What a person sees about the model - in any of its states and on both screens.
///
/// One type for onboarding and settings intentionally: these six states used to be
/// written in two places with different words, and any change had to be
/// enter twice. Second place sooner or later fell behind.
struct ModelStatus: Equatable {
    enum Tone: Equatable {
        case neutral
        case success
        case failure
    }

    struct Supplement: Equatable {
        enum ActionRole: Equatable {
            case install
            case cancel
        }

        let title: String
        let detail: String?
        let progress: Double?
        let progressLabel: String?
        let actionTitle: String?
        let actionRole: ActionRole?
    }

    enum Action: Hashable {
        case install
        case upgrade
        case retry
        case repair
        case cancel
        case delete
        /// Open the system's Keyboard settings: the Hebrew model is used
        /// while the keyboard is set to Hebrew, and this Mac has none.
        case keyboardSettings

        /// The button names the actual volume: full for a clean installation and
        /// only the remainder - when the hint is downloaded after the update.
        func title(downloadMegabytes: Int) -> String {
            switch self {
            case .install: return L10n.mac("Download · %@ MB", String(describing: downloadMegabytes))
            case .upgrade: return L10n.tr("Update speech model")
            case .retry: return L10n.tr("Try again")
            case .repair: return L10n.mac("Download again · %@ MB", String(describing: downloadMegabytes))
            case .cancel: return L10n.tr("Cancel download")
            case .delete: return L10n.tr("Delete")
            case .keyboardSettings: return L10n.tr("Keyboard settings…")
            }
        }

        /// VoiceOver hint: what will happen when you press it.
        func hint(downloadMegabytes: Int) -> String {
            switch self {
            case .install: return L10n.tr("Downloads about %@ MB. This is the only download the app needs.", String(describing: downloadMegabytes))
            case .upgrade: return L10n.tr("Downloads about %@ MB in the background. Dictation keeps working meanwhile.", String(describing: downloadMegabytes))
            case .retry: return L10n.tr("Restarts the model download from the beginning.")
            case .repair: return L10n.tr("Downloads and verifies a fresh copy of the model. The damaged copy is not used.")
            case .cancel: return L10n.tr("Stops the download and deletes the partially downloaded files.")
            case .delete: return L10n.tr("Frees up disk space. Dictation stops working until the model is downloaded again.")
            case .keyboardSettings: return L10n.tr("Opens System Settings, where you can add the Hebrew keyboard.")
            }
        }
    }

    /// Where it is shown - only the set of buttons depends on this.
    enum Place {
        case onboarding
        case settings
    }

    var title: String
    var detail: String?
    /// Percentage of completion, if meaningful.
    var progress: Double?
    /// The caption for the indicator is also the value for VoiceOver.
    var progressLabel: String?
    var actions: [Action]
    var tone: Tone
    /// What to announce to VoiceOver when the state changes.
    var announcement: String
    /// How much the install/repair button will download - the full volume or the remainder.
    var downloadMegabytes: Int = 500
    /// An optional model beside the one the app needs: its buttons are quiet,
    /// and they never say dictation depends on it.
    var isAddition = false

    /// The whole card in one line, for the places that have room for one — the
    /// menu and the try-out step — or nothing at all.
    ///
    /// A success tone means the model asks nothing of anyone: the files are
    /// usable and, whether the engine is loaded or resting, the next key press
    /// works. Everything else — missing, downloading, verifying, actually
    /// preparing, damaged, failing, being deleted — either needs the person or
    /// is visibly working, and says so.
    ///
    /// The menu used to write this line itself, from a ready model and a cold
    /// engine alone, and so it announced preparation of an engine residency had
    /// put to rest with nothing running. That is the setup screen's own bug on a
    /// second surface. One author for the sentence, and there is no second
    /// opinion to drift.
    var setupLine: String? {
        guard tone != .success else { return nil }
        return progressLabel.map { "\(title) · \($0)" } ?? title
    }

    func title(for action: Action) -> String {
        guard isAddition else { return action.title(downloadMegabytes: downloadMegabytes) }
        switch action {
        case .install: return L10n.mac("Download · %@ MB", String(describing: downloadMegabytes))
        case .repair: return L10n.mac("Download again · %@ MB", String(describing: downloadMegabytes))
        case .delete: return L10n.tr("Remove")
        case .upgrade, .retry, .cancel, .keyboardSettings: return action.title(downloadMegabytes: downloadMegabytes)
        }
    }

    func hint(for action: Action) -> String {
        guard isAddition else { return action.hint(downloadMegabytes: downloadMegabytes) }
        switch action {
        case .install, .repair:
            return L10n.tr("Downloads about %@ MB. Dictation keeps working meanwhile.", String(describing: downloadMegabytes))
        case .delete:
            return L10n.tr("Frees up disk space. Dictation in other languages is not affected.")
        case .upgrade, .retry, .cancel, .keyboardSettings:
            return action.hint(downloadMegabytes: downloadMegabytes)
        }
    }

    /// The card for a newer model while the previous one keeps dictating.
    ///
    /// Only the newer model's own state is shown here; whether dictation works
    /// is the main card's business, and during an upgrade it always does.
    static func upgrade(
        state: ModelState,
        downloadMegabytes: Int,
        modelName: String = (try? ModelManifest.bundled().displayName) ?? "OpenRamble Voice v5"
    ) -> ModelStatus {
        var status: ModelStatus
        switch state {
        case let .downloading(received, total):
            let label = L10n.tr("%@ of %@ MB", String(describing: megabytes(received)), String(describing: megabytes(total)))
            status = ModelStatus(
                title: L10n.tr("Updating to %@", modelName),
                detail: L10n.tr("Dictation keeps using the current model until verification finishes."),
                progress: total > 0 ? Double(received) / Double(total) : nil,
                progressLabel: label,
                actions: [.cancel],
                tone: .neutral,
                announcement: L10n.tr("Updating to %@", modelName)
            )
        case let .verifying(checked, total):
            status = ModelStatus(
                title: L10n.tr("Verifying %@", modelName),
                detail: nil,
                progress: total > 0 ? Double(checked) / Double(total) : nil,
                progressLabel: nil,
                actions: [],
                tone: .neutral,
                announcement: L10n.tr("Verifying %@", modelName)
            )
        case .failed, .repairRequired:
            status = ModelStatus(
                title: L10n.tr("%@ update failed", modelName),
                detail: L10n.tr("Dictation keeps using the current model. Nothing was changed."),
                progress: nil,
                progressLabel: nil,
                actions: [.retry],
                tone: .failure,
                announcement: L10n.tr("%@ update failed", modelName)
            )
        case .notInstalled, .ready, .deleting:
            status = ModelStatus(
                title: L10n.tr("%@ is available", modelName),
                detail: L10n.tr("More accurate in noisy rooms (%@ MB). Downloads in the background while your current model keeps dictating.", String(describing: downloadMegabytes)),
                progress: nil,
                progressLabel: nil,
                actions: [.upgrade],
                tone: .neutral,
                announcement: L10n.tr("%@ is available", modelName)
            )
        }
        status.downloadMegabytes = downloadMegabytes
        return status
    }

    /// The card for the optional Hebrew model.
    ///
    /// Whether dictation works is the main card's business: Hebrew is an
    /// addition, and every state here leaves the main model dictating. What
    /// the card has to get across is how Hebrew is chosen: a dictation or a
    /// recording follows the keyboard, and an imported file is asked. So it
    /// says so before the download, and on a Mac with no Hebrew keyboard it
    /// says what already works, files, and how to get the rest.
    static func hebrew(state: ModelState, place: Place, downloadMegabytes: Int, hasKeyboard: Bool) -> ModelStatus {
        let rule = L10n.tr("To dictate or record in Hebrew, switch your keyboard to Hebrew. A file you import asks which language it is in.")
        var status: ModelStatus
        switch state {
        case let .downloading(received, total):
            let label = L10n.tr("%@ of %@ MB", String(describing: megabytes(received)), String(describing: megabytes(total)))
            status = ModelStatus(
                title: L10n.tr("Downloading Hebrew"),
                detail: L10n.tr("Dictation keeps working while it downloads."),
                progress: total > 0 ? Double(received) / Double(total) : nil,
                progressLabel: label,
                actions: [.cancel],
                tone: .neutral,
                announcement: L10n.tr("Downloading Hebrew")
            )
        case let .verifying(checked, total):
            status = ModelStatus(
                title: L10n.tr("Checking Hebrew"),
                detail: nil,
                progress: total > 0 ? Double(checked) / Double(total) : nil,
                progressLabel: nil,
                actions: [],
                tone: .neutral,
                announcement: L10n.tr("Checking Hebrew")
            )
        case .ready where !hasKeyboard:
            // Downloaded, and nothing will use it yet: not a success to tick
            // off, and not a failure either. The next step is one button.
            status = ModelStatus(
                title: L10n.tr("Hebrew is downloaded"),
                detail: L10n.tr("Files you import can be transcribed in Hebrew now. To dictate or record in Hebrew, add the Hebrew keyboard and switch to it."),
                progress: nil,
                progressLabel: nil,
                actions: place == .settings ? [.keyboardSettings, .delete] : [.keyboardSettings],
                tone: .neutral,
                announcement: L10n.tr("Hebrew is downloaded")
            )
        case .ready:
            status = ModelStatus(
                title: L10n.tr("Hebrew is ready"),
                detail: rule,
                progress: nil,
                progressLabel: nil,
                // Removing a model is a Settings matter, as for the main one.
                actions: place == .settings ? [.delete] : [],
                tone: .success,
                announcement: L10n.tr("Hebrew is ready")
            )
        case .failed:
            status = ModelStatus(
                title: L10n.tr("Hebrew didn't download"),
                detail: L10n.tr("Dictation in other languages is not affected."),
                progress: nil,
                progressLabel: nil,
                actions: [.retry],
                tone: .failure,
                announcement: L10n.tr("Hebrew didn't download")
            )
        case .repairRequired:
            status = ModelStatus(
                title: L10n.tr("Hebrew needs a repair"),
                detail: L10n.tr("Dictation in other languages is not affected."),
                progress: nil,
                progressLabel: nil,
                actions: place == .settings ? [.repair, .delete] : [.repair],
                tone: .failure,
                announcement: L10n.tr("Hebrew needs a repair")
            )
        case .deleting:
            status = ModelStatus(
                title: L10n.tr("Removing Hebrew"),
                detail: nil,
                progress: nil,
                progressLabel: nil,
                actions: [],
                tone: .neutral,
                announcement: L10n.tr("Removing Hebrew")
            )
        case .notInstalled:
            status = ModelStatus(
                title: L10n.tr("Hebrew"),
                detail: L10n.tr("Optional. For audio files in Hebrew, and for dictating or recording while your keyboard is set to Hebrew."),
                progress: nil,
                progressLabel: nil,
                actions: [.install],
                tone: .neutral,
                announcement: L10n.tr("Hebrew")
            )
        }
        status.downloadMegabytes = downloadMegabytes
        status.isAddition = true
        return status
    }

    /// The second model for one language, in Settings and on Home. Dictation
    /// works in every state of it.
    ///
    /// `canDownload`: whether Ramble has an address for it. One that was put
    /// here by hand can't be fetched again, so it isn't offered for removal.
    static func secondEar(state: ModelState, downloadMegabytes: Int, canDownload: Bool) -> ModelStatus {
        var status = ModelStatus(
            title: L10n.tr("Speech model"), detail: nil, progress: state.progress, progressLabel: nil,
            actions: [], tone: .neutral, announcement: "", downloadMegabytes: downloadMegabytes, isAddition: true
        )
        switch state {
        case .notInstalled:
            status.detail = SecondEarWords.whatItDoes
            status.actions = [.install]
        case let .downloading(received, total):
            status.title = L10n.tr("Downloading the speech model")
            status.detail = L10n.tr("Dictation keeps working while it downloads.")
            status.progressLabel = L10n.tr(
                "%@ of %@ MB", String(describing: megabytes(received)), String(describing: megabytes(total))
            )
            status.actions = [.cancel]
        case .verifying:
            status.title = L10n.tr("Verifying download")
        case .ready:
            status.title = L10n.tr("Speech model ready")
            status.actions = canDownload ? [.delete] : []
            status.tone = .success
        case let .failed(error):
            status.title = message(for: error)
            status.detail = L10n.tr("Dictation keeps working without it.")
            status.actions = [.retry]
            status.tone = .failure
        case .repairRequired:
            status.title = L10n.tr("Speech model needs repair")
            status.detail = L10n.tr("Dictation keeps working without it.")
            status.actions = canDownload ? [.repair, .delete] : []
            status.tone = .failure
        case .deleting:
            status.title = L10n.tr("Deleting speech model")
        }
        status.announcement = status.title
        return status
    }

    /// The card reads three facts, and never guesses: is the recognizer
    /// usable, is preparation actually running right now, and how far along it
    /// is. Claiming "preparing" from readiness alone is what once left a fresh
    /// install staring at a promise nothing was keeping.
    static func make(
        state: ModelState,
        preparation: EnginePreparationState? = nil,
        place: Place,
        downloadMegabytes: Int = 500,
        isEngineReady: Bool = true,
        isPreparingEngine: Bool = false,
        hasMirror: Bool = true,
        modelName: String? = nil
    ) -> ModelStatus {
        var status = makeStatus(
            state: state,
            preparation: preparation,
            place: place,
            downloadMegabytes: downloadMegabytes,
            isEngineReady: isEngineReady,
            isPreparingEngine: isPreparingEngine,
            hasMirror: hasMirror,
            modelName: modelName
        )
        status.downloadMegabytes = downloadMegabytes
        return status
    }

    private static func makeStatus(
        state: ModelState,
        preparation: EnginePreparationState?,
        place: Place,
        downloadMegabytes: Int,
        isEngineReady: Bool = true,
        isPreparingEngine: Bool = false,
        hasMirror: Bool = true,
        modelName: String? = nil
    ) -> ModelStatus {
        switch state {
        case .notInstalled:
            let normalizedName = modelName.flatMap { $0.isEmpty ? nil : $0 }
            return ModelStatus(
                title: normalizedName ?? L10n.tr("Speech model not installed"),
                detail: hasMirror
                    // The button beside it names the size; the sentence says
                    // what happens once and what is true ever after.
                    ? L10n.tr("Downloads once. After that it works without the internet.")
                    : L10n.tr("Downloads once. After that it works without the internet."),
                progress: nil,
                progressLabel: nil,
                actions: [.install],
                tone: .neutral,
                announcement: L10n.tr("Speech model not installed")
            )

        case let .downloading(received, total):
            let label = L10n.tr("%@ of %@ MB", String(describing: megabytes(received)), String(describing: megabytes(total)))
            return ModelStatus(
                title: L10n.tr("Downloading the speech model"),
                // The same fact serves two different moments: in onboarding the
                // card stands under a title that already says it is downloading,
                // so it says what the wait buys; in settings they are just visiting.
                detail: place == .onboarding
                    ? L10n.tr("After that, Ramble works without the internet.")
                    : L10n.tr("You can keep working. The download won’t be interrupted."),
                progress: state.progress,
                progressLabel: label,
                actions: [.cancel],
                tone: .neutral,
                // Exact progress stays available on the ProgressView. Keeping the
                // proactive announcement stable prevents VoiceOver from speaking
                // on every network progress callback.
                announcement: L10n.tr("Downloading the speech model")
            )

        case let .verifying(checked, total):
            let label = L10n.tr("File %@ of %@", String(describing: checked), String(describing: total))
            return ModelStatus(
                title: L10n.tr("Verifying download"),
                detail: L10n.tr("Checking every file against its checksum."),
                progress: state.progress,
                progressLabel: label,
                actions: [],
                tone: .neutral,
                announcement: L10n.tr("Verifying download")
            )

        case .ready:
            // Three honest states, never blurred: preparing (with real steps),
            // resting (given back on purpose, comes back on the next press),
            // and ready. Saying "preparing" without work behind it is the
            // sentence that made a first run feel broken.
            if !isEngineReady, isPreparingEngine {
                let step = preparation?.step ?? 1
                let total = EnginePreparationState.stepCount
                return ModelStatus(
                    title: L10n.tr("Preparing the speech model"),
                    // Live seconds, not "usually 20-40": a wait with a moving
                    // counter reads as work, without one it reads as stuck.
                    detail: preparation?.detail
                        ?? L10n.tr("Preparing the speech model for this Mac. This happens once."),
                    progress: Double(step - 1) / Double(total),
                    progressLabel: preparation.map { L10n.tr("Step %@ of %@ · %@", String(describing: step), String(describing: total), String(describing: $0.title)) }
                        ?? L10n.tr("Step %@ of %@", String(describing: step), String(describing: total)),
                    actions: place == .settings ? [.delete] : [],
                    tone: .neutral,
                    announcement: L10n.tr("Preparing the speech model, step %@ of %@", String(describing: step), String(describing: total))
                )
            }
            let name = modelName.flatMap { $0.isEmpty ? nil : $0 }
            let resolvedTitle = name ?? L10n.tr("Speech model ready")
            if !isEngineReady {
                return ModelStatus(
                    title: resolvedTitle,
                    detail: L10n.tr("Ready. It loads when you next dictate."),
                    progress: nil,
                    progressLabel: nil,
                    actions: place == .settings ? [.delete] : [],
                    tone: .success,
                    announcement: L10n.tr("Speech model ready, resting")
                )
            }
            return ModelStatus(
                title: resolvedTitle,
                detail: place == .settings && name != nil ? L10n.tr("Ready for offline dictation.") : nil,
                progress: nil,
                progressLabel: nil,
                actions: place == .settings ? [.delete] : [],
                tone: .success,
                announcement: L10n.tr("Speech model ready")
            )

        case let .repairRequired(detail):
            let reason = message(for: .repairRequired(detail))
            return ModelStatus(
                title: L10n.tr("Speech model needs repair"),
                detail: reason,
                progress: nil,
                progressLabel: nil,
                actions: [.repair],
                tone: .failure,
                announcement: L10n.tr("Speech model needs repair. %@", String(describing: reason))
            )

        case let .failed(error):
            let reason = message(for: error)
            let requiresRepair: Bool
            if case .repairRequired = error {
                requiresRepair = true
            } else {
                requiresRepair = false
            }
            return ModelStatus(
                title: requiresRepair ? L10n.tr("Speech model needs repair") : L10n.tr("Speech model installation failed"),
                detail: reason,
                progress: nil,
                progressLabel: nil,
                actions: [requiresRepair ? .repair : .retry],
                tone: .failure,
                announcement: requiresRepair
                    ? L10n.tr("Speech model needs repair. %@", String(describing: reason))
                    : L10n.tr("Speech model installation failed. %@", String(describing: reason))
            )

        case .deleting:
            return ModelStatus(
                title: L10n.tr("Deleting speech model"),
                detail: nil,
                progress: nil,
                progressLabel: nil,
                actions: [],
                tone: .neutral,
                announcement: L10n.tr("Deleting speech model")
            )
        }
    }

    /// Error in human words.
    ///
    /// Previously, `String(describing:)` was printed here - that is, the person saw
    /// `notEnoughDiskSpace(requiredBytes: 594000000, availableBytes: 1200000)`
    /// and should have guessed that there was no space on the disk.
    static func message(for error: ModelStoreError) -> String {
        switch error {
        case let .notEnoughDiskSpace(required, available):
            return L10n.tr("Not enough disk space: %@ MB needed, %@ MB free.", String(describing: megabytes(required)), String(describing: megabytes(available)))
        case let .download(detail):
            return L10n.tr("Download failed: %@", String(describing: detail))
        case let .verification(detail):
            return L10n.tr("The download didn't match its checksums: %@", String(describing: detail))
        case let .install(detail):
            return L10n.tr("Couldn't put the files in place: %@", String(describing: detail))
        case .repairRequired:
            return L10n.tr("The model is damaged or incomplete. Download it again.")
        case let .manifest(detail):
            return L10n.tr("The model's file list is corrupted: %@", String(describing: detail))
        case let .importSource(detail):
            return L10n.tr("That folder didn't work: %@", String(describing: detail))
        case .cancelled:
            return L10n.tr("Download cancelled.")
        }
    }

    /// The small model that tells voices apart, while it is missing, downloading
    /// or failed. `nil` when there is nothing left to do.
    static func speakerSupplement(for speakerState: ModelState?, megabytes: Int) -> Supplement? {
        guard let speakerState else { return nil }
        switch speakerState {
        case .ready, .deleting:
            return nil
        case .notInstalled:
            return Supplement(
                title: L10n.mac("Telling voices apart needs one more small download"),
                detail: L10n.tr("Separates your voice from others on this Mac."),
                progress: nil,
                progressLabel: nil,
                actionTitle: L10n.mac("Download · %@ MB", String(describing: megabytes)),
                actionRole: .install
            )
        case let .downloading(received, total):
            let label = L10n.tr("%@ of %@ MB", String(describing: Self.megabytes(received)), String(describing: Self.megabytes(total)))
            return Supplement(
                title: L10n.mac("Getting what tells voices apart"),
                detail: nil,
                progress: speakerState.progress,
                progressLabel: label,
                actionTitle: L10n.tr("Cancel"),
                actionRole: .cancel
            )
        case .verifying:
            return Supplement(
                title: L10n.mac("Getting what tells voices apart"),
                detail: nil,
                progress: speakerState.progress,
                progressLabel: nil,
                actionTitle: nil,
                actionRole: nil
            )
        case .failed, .repairRequired:
            return Supplement(
                title: L10n.mac("The download for telling voices apart failed"),
                detail: L10n.tr("Dictation keeps working without it."),
                progress: nil,
                progressLabel: nil,
                actionTitle: L10n.mac("Retry · %@ MB", String(describing: megabytes)),
                actionRole: .install
            )
        }
    }

    /// Bytes to megabytes, as Finder counts them and rounded as the button that
    /// started the download: "14 MB" there is not "of 13 MB" here.
    private static func megabytes(_ bytes: Int64) -> Int {
        Int((bytes + 500_000) / 1_000_000)
    }
}
