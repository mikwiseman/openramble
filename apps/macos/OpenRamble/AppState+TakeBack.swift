import DictationCore
import Foundation

/// Words that Ramble isn't sure of are put in like all others. What they cost where they are
/// wrong is one click, so for a moment "Undo" stands beside them.
extension AppState {
    /// - Parameter pastedAt: Ramble's own ⌘V is a key, too, and macOS counts it a moment later.
    func offerToTakeBack(
        _ session: DictationSessionID, from target: TargetApplication?, pastedAt: ContinuousClock.Instant = .now
    ) {
        endTakeBack()
        // A terminal has no Undo, a remote desktop loses its ⌘, and what is tried on a page of Ramble stands there
        // to be read.
        guard let target, PromptModePolicy.category(for: target) != .terminal, !RemoteDesktop.isShown(by: target),
              !isPractice(session), let presenter = overlay as? any TakeBackPresenting, waitingWords == nil else { return }
        let writtenAt = pastedAt + .milliseconds(100), inserter = inserter
        // They went on at once, before History had the words.
        guard !inserter.hasTyped(since: writtenAt) else { return }
        presenter.onTakeBack = { [weak self] in self?.takeBack(from: target, writtenAt: writtenAt) }
        waitingPresenter?.showOutcome(.unsure)
        takeBackWatch = Task { [weak presenter] in
            for _ in 0 ..< 60 {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
                // Undo would take what they typed since.
                if inserter.hasTyped(since: writtenAt) {
                    presenter?.endTakeBack()
                    return
                }
            }
        }
    }

    func endTakeBack() {
        takeBackWatch?.cancel()
        takeBackWatch = nil
    }

    private func takeBack(from target: TargetApplication, writtenAt: ContinuousClock.Instant) {
        endTakeBack()
        // What they write there now corrects nothing: those words were never theirs.
        editWatcher.cancel()
        Task { [weak self, inserter] in
            do {
                try await inserter.takeBack(from: target, writtenAt: writtenAt)
            } catch {
                self?.notify(DictationNotice(kind: .info, topic: .undoByHand, message: L10n.mac("Click where the words are and press ⌘Z.")))
            }
        }
    }
}
