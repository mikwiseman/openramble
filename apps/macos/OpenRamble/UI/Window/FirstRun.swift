import DictationCore

/// When the window opens on Welcome by itself.
enum FirstRun {
    /// Whoever has said something with Ramble is past it, also when an earlier
    /// version was closed in the middle of its setup. What is still missing is
    /// asked for on Home.
    static func isOver(isFinished: Bool, dictations: Int, recordings: Int, counted: Int) -> Bool {
        isFinished || dictations > 0 || recordings > 0 || counted > 0
    }
}

extension AppState {
    /// Asked when the app starts and when it is opened again. Once it is over,
    /// it stays over: deleting everything later does not bring Welcome back.
    func isPastTheFirstRun() -> Bool {
        let isFinished = hasCompletedOnboarding
        let isOver = FirstRun.isOver(
            isFinished: isFinished,
            dictations: history.count,
            recordings: recordings.count,
            // Counted also where nothing is kept.
            counted: rambleStats.totalTakes
        )
        evaluateWhatsNew(returning: isOver)
        if isOver, !isFinished { finishOnboarding() }
        return isOver
    }
}
