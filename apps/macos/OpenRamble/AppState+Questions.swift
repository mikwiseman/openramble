import DictationCore
import Foundation

/// An AI app asks, and its question stands in the small window. A tap of the dictation key opens the
/// microphone for the answer, and only the app that asked gets the words. Holding the key or tapping it
/// twice dictates as always, into the app in front, and the question comes back afterwards.
extension AppState {
    /// The question that can be answered now.
    private var askedNow: SpokenQuestion? {
        guard dictationState == .idle, !isRecoveryOperationActive else { return nil }
        return (overlay as? any QuestionPresenting)?.visibleQuestion
    }

    private var questionPost: QuestionPost? { (try? paths.support()).map(QuestionPost.init(support:)) }

    func beginHearingQuestions() {
        (overlay as? any QuestionPresenting)?.onAnswer = { [weak self] in self?.answerByHand() }
        (overlay as? any QuestionPresenting)?.onNotNow = { [weak self] in self?.putQuestionOff() }
        questionPost?.takeAll().forEach(hear)
    }

    func hearQuestion(_ id: String?) {
        if let id = id.flatMap(UUID.init(uuidString:)), let question = questionPost?.takeQuestion(id) { hear(question) }
    }

    private func hear(_ question: SpokenQuestion) {
        let asker = DispatchSource.makeProcessSource(identifier: question.asker, eventMask: .exit, queue: .main)
        asker.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.withdraw(question) }
        }
        asker.resume()
        askers[question.id] = asker
        guard ProcessLife.isRunning(question.asker) else { return withdraw(question) }
        questions.append(question)
    }

    /// Answered, put off, or nobody wants to know any more.
    private func withdraw(_ question: SpokenQuestion) {
        askers.removeValue(forKey: question.id)?.cancel()
        questions.removeAll { $0.id == question.id }
        guard let answered, answered.question.id == question.id else { return }
        self.answered = nil
        // Nobody hears them any more. What they said so far waits in the small window.
        if let controller, controller.takeBeingSaid == answered.session, !controller.isNextTakeOpen {
            controller.stopHandsFree()
        }
    }

    private func putQuestionOff() {
        guard let question = askedNow, let post = questionPost else { return }
        withdraw(question)
        Task { try? await post.give(.notNow, to: question) }
    }

    // MARK: The answer

    /// Whoever asked, in the place of a window. Where they are gone the words wait as after a paste that failed.
    private func asker(of question: SpokenQuestion, withdrawn: Bool = false) -> TargetApplication {
        let post = withdrawn ? nil : questionPost
        var asker = TargetApplication(
            bundleIdentifier: nil, processIdentifier: question.asker, localizedName: question.name
        )
        asker.takesWords = { [weak self] words in
            guard let post else { throw QuestionPost.NotTaken() }
            try await post.give(.words(words), to: question)
            await self?.wasAnswered(question, with: words)
        }
        return asker
    }

    private func wasAnswered(_ question: SpokenQuestion, with words: String) {
        withdraw(question)
        waitingPresenter?.showOutcome(.answered(question.name, words: coverHistoryText ? "" : words))
    }

    private func answerByHand() {
        guard sessionIsAvailable, let question = askedNow else { return }
        let asker = asker(of: question)
        beginKeyTake(handsFree: true, hardware: true) { asker }
        if controller?.takeTarget == asker { noteAnswer(to: question) }
    }

    private func noteAnswer(to question: SpokenQuestion) {
        answered = controller?.currentSessionID.map { ($0, question) }
    }

    /// The take that answers is over, or another one runs.
    func followAnswer() {
        if let answered, dictationState == .idle || answered.session != controller?.currentSessionID { self.answered = nil }
    }

    func showQuestion() {
        (overlay as? any QuestionPresenting)?.setQuestion(
            waitingWords == nil && dictationState != .inserting ? questions.first : nil,
            answered: answered?.question
        )
    }

    // MARK: The key

    /// The microphone is open from the press on, whatever it becomes. A tap is known when the key comes up.
    func beginKeyTakeOverAQuestion() {
        leaveQuestionUnderKey()
        let question = askedNow
        beginKeyTake()
        guard let question, dictationState != .idle else { return }
        waitingPresenter?.setKeyDown(true)
        questionUnderKey = (question, Task { [weak self] in
            // A tap is over by then, also one that a second might have followed. What goes on is a dictation.
            try? await Task.sleep(for: .milliseconds(400))
            if !Task.isCancelled { self?.waitingPresenter?.setKeyDown(false) }
        })
    }

    @discardableResult
    func leaveQuestionUnderKey() -> SpokenQuestion? {
        guard let (question, limit) = questionUnderKey else { return nil }
        limit.cancel()
        questionUnderKey = nil
        waitingPresenter?.setKeyDown(false)
        return question
    }

    /// Whether the key was only tapped over a question. Then this take is the answer.
    func keyCameUpOverAQuestion() -> Bool {
        guard let question = leaveQuestionUnderKey(),
              let down = hotkeyMonitor.pressedAt, let up = hotkeyMonitor.releasedAt,
              down.duration(to: up) < .seconds(DictationDurationPolicy.minimum) else { return false }
        // They tapped to answer it. Where it went away in this moment, no word goes into the app in front.
        let withdrawn = !questions.contains(question)
        guard controller?.answer(asker(of: question, withdrawn: withdrawn)) == true else { return false }
        // The names in that app are none of the answer's.
        clearFieldContext()
        clearRepoContext()
        if withdrawn { controller?.stopHandsFree() } else { noteAnswer(to: question) }
        return true
    }
}

extension SpokenQuestion {
    /// Who asks, for a sentence.
    var name: String { from ?? L10n.mac("An AI app") }
}
