import Foundation

/// Decides which speech model answers during first setup, when to switch from
/// the tiny starter model to the full speech model without interrupting an
/// active dictation, and what status line to show the person.
///
/// The tiny 33 MB starter pack covers English, Russian, and Ukrainian only.
/// For every other language — or when no starter runner and manifest are
/// present — this policy skips the starter and downloads the full model
/// directly. The starter stays on disk as a fallback until the full model has
/// verified, warmed up, and taken over while recognition is idle.
public struct FirstMinuteModelPolicy: Sendable, Equatable {
    public enum SlotState: Sendable, Equatable {
        case absent
        case downloading(receivedBytes: Int64, totalBytes: Int64)
        case verifying
        /// Verified on disk. `isWarmedUp` becomes true only after the engine
        /// loads the model and completes its first warm-up pass.
        case ready(isWarmedUp: Bool)
        case failed

        public var isReadyOnDisk: Bool {
            if case .ready = self { return true }
            return false
        }

        public var isWarmedUp: Bool {
            if case .ready(true) = self { return true }
            return false
        }

        public var isTransferring: Bool {
            switch self {
            case .downloading, .verifying: true
            case .absent, .ready, .failed: false
            }
        }
    }

    public enum ActiveModel: Sendable, Equatable {
        case none
        /// Temporary tiny speech model answering while the full model arrives.
        case starter
        /// The full speech model.
        case main
    }

    public enum DownloadTarget: Sendable, Equatable {
        case none
        /// Fetch the tiny starter first so dictation begins within a minute.
        case starter
        /// Fetch the full speech model (directly, or in the background once
        /// the starter is ready).
        case main
    }

    public enum SwitchAction: Sendable, Equatable {
        /// Keep the currently loaded model.
        case keep
        /// Recognition is idle and the full model is verified on disk: load
        /// and warm up the full model before deleting the starter.
        case switchToMain
        /// The full model is verified on disk, but a dictation or recording is
        /// in flight: keep serving the starter and switch once idle.
        case waitForIdle
    }

    public enum Notice: Sendable, Equatable {
        case usingStarterWhileMainStarts
        case usingStarterWhileMainDownloads(receivedMegabytes: Int, totalMegabytes: Int)
        case usingStarterWhileMainVerifies
        case switchPendingAfterTake
        case usingStarterAfterMainFailed

        /// Honest plain-language status line while the starter model answers.
        public func message(language: AppLanguage? = nil) -> String {
            switch self {
            case .usingStarterWhileMainStarts:
                return L10n.tr(
                    "You can dictate now. The full speech model is downloading.",
                    language: language
                )
            case let .usingStarterWhileMainDownloads(received, total):
                return L10n.tr(
                    "You can dictate now. The full speech model is downloading (%@ of %@ MB).",
                    String(received),
                    String(total),
                    language: language
                )
            case .usingStarterWhileMainVerifies:
                return L10n.tr(
                    "You can dictate now. Checking the full speech model.",
                    language: language
                )
            case .switchPendingAfterTake:
                return L10n.tr(
                    "The full speech model will take over after this dictation.",
                    language: language
                )
            case .usingStarterAfterMainFailed:
                return L10n.tr(
                    "Using the starter speech model. The full model didn’t download.",
                    language: language
                )
            }
        }
    }

    /// Languages covered by the 33 MB starter model.
    public static let starterLanguages: Set<AppLanguage> = [.english, .russian, .ukrainian]

    /// Whether first setup should use the starter stand-in.
    public let usesStarter: Bool
    /// Which model answers dictation right now.
    public let answering: ActiveModel
    /// Which model the downloader should fetch next.
    public let nextDownload: DownloadTarget
    /// Whether to switch models now or wait for the current take to end.
    public let switchAction: SwitchAction
    /// Whether temporary starter files may safely be removed now.
    public let removesStarter: Bool
    /// Honest status line when the starter is answering; `nil` otherwise.
    public let notice: Notice?

    public init(
        language: AppLanguage,
        starterAvailable: Bool = true,
        starter: SlotState,
        main: SlotState,
        currentlyServing: ActiveModel = .none,
        isRecognitionInProgress: Bool = false
    ) {
        let starterEligible = starterAvailable && Self.starterLanguages.contains(language)
        self.usesStarter = starterEligible && !main.isWarmedUp

        let resolvedAnswering: ActiveModel
        let resolvedSwitch: SwitchAction
        let resolvedRemove: Bool

        if isRecognitionInProgress, currentlyServing != .none {
            // Never swap models or delete files under an active dictation or recording.
            resolvedAnswering = currentlyServing
            resolvedSwitch = (currentlyServing == .starter && main.isReadyOnDisk) ? .waitForIdle : .keep
            resolvedRemove = false
        } else if main.isReadyOnDisk {
            resolvedAnswering = .main
            resolvedSwitch = (currentlyServing == .main) ? .keep : .switchToMain
            // Keep the starter as fallback until the full model has warmed up
            // and the engine is no longer holding the starter open.
            resolvedRemove = main.isWarmedUp
                && !isRecognitionInProgress
                && currentlyServing != .starter
                && starter != .absent
                && !starter.isTransferring
        } else if starterEligible, starter.isReadyOnDisk {
            resolvedAnswering = .starter
            resolvedSwitch = .keep
            resolvedRemove = false
        } else {
            resolvedAnswering = .none
            resolvedSwitch = .keep
            let unusableStarterOnDisk = starter == .failed || (!starterEligible && starter.isReadyOnDisk)
            resolvedRemove = !isRecognitionInProgress && currentlyServing != .starter && unusableStarterOnDisk
        }

        self.answering = resolvedAnswering
        self.switchAction = resolvedSwitch
        self.removesStarter = resolvedRemove

        if main.isReadyOnDisk || main.isTransferring {
            self.nextDownload = .none
        } else if starterEligible, starter == .absent {
            self.nextDownload = .starter
        } else if starter.isTransferring {
            self.nextDownload = .none
        } else {
            self.nextDownload = .main
        }

        if resolvedAnswering == .starter {
            if resolvedSwitch == .waitForIdle {
                self.notice = .switchPendingAfterTake
            } else {
                switch main {
                case let .downloading(received, total) where total > 0:
                    self.notice = .usingStarterWhileMainDownloads(
                        receivedMegabytes: Self.megabytes(received),
                        totalMegabytes: Self.megabytes(total)
                    )
                case .absent, .downloading:
                    self.notice = .usingStarterWhileMainStarts
                case .verifying, .ready:
                    self.notice = .usingStarterWhileMainVerifies
                case .failed:
                    self.notice = .usingStarterAfterMainFailed
                }
            }
        } else {
            self.notice = nil
        }
    }

    /// Bytes rounded to Finder-style decimal megabytes, matching setup copy.
    private static func megabytes(_ bytes: Int64) -> Int {
        Int((max(0, bytes) + 500_000) / 1_000_000)
    }
}
