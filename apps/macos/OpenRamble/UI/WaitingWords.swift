import DictationCore
import Foundation

/// Words that could not land, waiting where the person works.
///
/// A paste can fail for reasons the person can fix in a second: another app
/// protects typing, or focus is not in a text field. The words stay on the
/// take block, in full, with one action bound to the dictation key. The block says
/// what happened in two words; why, Home and the menu say. Nothing sends the
/// person to the menu bar.
///
/// A pure type: what the block says and what the key does are decided here and
/// checked by a state table, not by looking at the screen.
struct WaitingWords: Equatable {
    /// Why the paste did not land.
    enum Cause: Equatable {
        /// Secure input is on: a password field, or a terminal that protects
        /// typing. One system-wide state, so the app named is a best guess.
        case typingProtected(by: String?)
        /// Secure input went away while the words waited.
        case typingWorksAgain
        /// ⌘V was sent and nothing read it: focus is not in a text field.
        case noTextField
        /// The same, in Ramble's own window and by somebody who tries the key
        /// out: nothing went wrong.
        case triedInRamble
        /// The app that had focus at the start is no longer in front.
        case targetChanged
        /// ⌘V was sent, and nothing said in time whether it arrived. The words may be
        /// there already.
        case mayBeThere
        /// Anything else. Trying the paste again is the whole answer.
        case notPasted

        /// So many dictations are tries. After them a person knows where words
        /// land, and wants to hear why these did not.
        static let tries = 3

        /// The cause, from what the paste reported. `inRamble`: Ramble's own
        /// window was in front. `takes`: how many dictations there were, with
        /// this one.
        init(
            _ failure: TextInsertionError?, protectedBy holder: String? = nil,
            inRamble: Bool = false, takes: Int = .max
        ) {
            switch failure {
            case .secureInputActive: self = .typingProtected(by: holder)
            case .pasteNotRead: self = inRamble && takes <= Self.tries ? .triedInRamble : .noTextField
            case .targetChanged: self = .targetChanged
            default: self = .notPasted
            }
        }
    }

    /// What a tap of the dictation key does while these words wait.
    enum Action: Equatable {
        /// Our ⌘V went out and nobody read it while typing is protected.
        /// Whatever stopped it, the person's own ⌘V gets through, so the key
        /// copies and their ⌘V pastes.
        case copy
        case paste
        case retry
    }

    /// The words, as they would have been pasted.
    var words: String
    var cause: Cause
    /// Nobody asked to put a failed reply in the front window or on the clipboard.
    var isAnswer = false
    /// The words are on the clipboard and wait for the person's own ⌘V.
    var isCopied = false
    /// An automatic copy can be interrupted before the person sees it.
    var copiedByUser = false
    /// History could not keep this take, so the block is the only place the
    /// words are. Said on the block, and Later does not claim otherwise.
    var isKeptNowhereElse = false
    /// Intentionally skipped.
    var omittedFromHistory = false
    var editFailure: String?
    /// Belongs to a stopped take that Delete all already cleared: wait in memory
    /// only, never auto-copy, and drop every reference once delivered.
    var fromDeletedTake = false
    /// The person hides the text of their dictations, in this window too.
    var isCovered = false
    var hasHistoryCopy: Bool { !omittedFromHistory && !isKeptNowhereElse }

    /// An actual storage failure needs attention. Dismiss is separate after Copy.
    var canKeepForLater: Bool { !isCopied && !isKeptNowhereElse }

    /// Copied words are the person's by now, and don't stay in the way. Words that are nowhere else do.
    var leavesByItself: Bool { isCopied }

    /// Whether a tap of the dictation key acts on them. Copied words have nothing left to press.
    var keyActs: Bool { !isCopied }

    /// What else the person must know, or `nil`.
    var note: String? {
        isKeptNowhereElse ? L10n.mac("This dictation couldn’t be saved.") : nil
    }

    var action: Action {
        if isAnswer { return .copy }
        if editFailure != nil { return .retry }
        if case .typingProtected = cause { return .copy }
        return .paste
    }

    var glyph: StateGlyph { isCopied ? .copied : .waiting }

    /// Which card it is, and whether there is one at all.
    var topic: NoticeTopic {
        if cause == .mayBeThere { return .mayBeThere }
        if isCopied { return cause == .triedInRamble ? .triedInRamble : .copied }
        return editFailure == nil ? .notPasted : .editFailed
    }

    /// What the card says. The words, the button and the key beside it say the rest.
    var headline: String {
        switch topic {
        case .editFailed: return editFailure ?? ""
        case .mayBeThere: return reason(key: "")
        default: return isCopied ? L10n.tr("Copied. Press ⌘V to paste.") : L10n.tr("Not pasted.")
        }
    }

    /// Why, in about eight words, for Home, the menu and VoiceOver. `key` is the dictation key's short name.
    func reason(key: String) -> String {
        if let editFailure { return editFailure }
        if isCopied {
            switch cause {
            case .noTextField:
                return L10n.tr("Copied. No text field here. Press ⌘V to paste.")
            case .triedInRamble:
                return L10n.mac(
                    "That is how it works. Now click into any app and hold %@.", HomeWords.key(key, isFirst: false)
                )
            case let .typingProtected(holder?):
                return L10n.tr("Copied. %@ is blocking paste. Press ⌘V to paste.", holder)
            case .typingProtected(nil):
                return L10n.tr("Copied. macOS blocks typing here. Press ⌘V to paste.")
            case .targetChanged:
                return L10n.mac("You switched to another app.") + " " + L10n.tr("Copied. Press ⌘V to paste.")
            case .mayBeThere:
                return L10n.tr("If your words aren’t there, press ⌘V.")
            case .typingWorksAgain, .notPasted:
                return L10n.tr("Copied. Press ⌘V to paste.")
            }
        }
        switch cause {
        case let .typingProtected(holder?):
            return L10n.tr("Didn’t paste: %@ is blocking paste.", holder)
        case .typingProtected(nil):
            return L10n.tr("macOS blocks typing right now, as in password fields.")
        case .typingWorksAgain:
            return L10n.tr("Typing works again.")
        case .noTextField, .triedInRamble:
            return L10n.tr("No text field. Click one, then tap %@.", Self.midSentence(key))
        case .targetChanged:
            return L10n.mac("You switched to another app.") + " " + L10n.tr("Not pasted.")
        case .mayBeThere:
            return L10n.tr("The paste couldn't be confirmed in time. Your words are waiting and may already be in place.")
        case .notPasted:
            return L10n.tr("Not pasted.")
        }
    }

    /// The first line of the menu. The reason says it all, except for good
    /// news, which needs to say what it is about.
    func menuLine(key: String) -> String {
        guard cause == .typingWorksAgain, !isCopied else { return reason(key: key) }
        return L10n.tr("Your last dictation was not pasted.") + " " + reason(key: key)
    }

    /// The key's name inside a sentence. English keeps "Right ⌘"; the others
    /// write «правый ⌘», because a capital there reads as a new sentence. A
    /// name that begins with the key itself keeps it: "Command rechts".
    static func midSentence(_ key: String) -> String {
        guard L10n.shared.language != .english, let first = key.first,
              !["Command", "Comando", "Control", "Option", "Opción", "Fn"].contains(where: key.hasPrefix) else { return key }
        return first.lowercased() + key.dropFirst()
    }

    /// What the key does, as the word beside its cap: "copies", "pastes".
    var actionVerb: String {
        switch action {
        case .copy: return L10n.tr("Copy")
        case .paste: return L10n.tr("Paste")
        case .retry: return L10n.tr("Retry")
        }
    }

    /// The whole block, for VoiceOver: state, reason, then what the key does.
    /// Never the words themselves: they would be read aloud to the room.
    func accessibilityLabel(keyName: String, key: String) -> String {
        if let editFailure { return [editFailure, keyName, actionVerb].joined(separator: " ") }
        if !keyActs { return reason(key: key) }
        let job = action == .copy
            ? L10n.tr("%@ copies.", keyName)
            : L10n.tr("%@ pastes.", keyName)
        return [L10n.tr("Your last dictation was not pasted."), reason(key: key), job].joined(separator: " ")
    }
}

/// Words that no History has each get a turn, even when two takes have exactly the same words.
/// What History has never comes back once its card was seen. But where the next dictation had begun
/// before the paste failed, nobody has seen one, and the person believes that the words are there.
/// So the last of these is said once, if nothing newer waits.
struct UnseenWaitingWords {
    typealias Take = (waiting: WaitingWords, file: RecordingDisposition?, take: TakeSaveNotice?)
    var takes: [Take] = []
    var hasUnsaved: Bool { takes.first?.waiting.hasHistoryCopy == false }

    /// `interrupted`: the card was on the screen when a new dictation began.
    mutating func keep(_ take: Take, interrupted: Bool = false) {
        guard !take.waiting.copiedByUser else { return }
        if take.waiting.hasHistoryCopy {
            if !interrupted, !hasUnsaved { takes = [take] }
            return
        }
        if !hasUnsaved { takes.removeAll() }
        // A new recording can interrupt the front card. The clipboard
        // may have changed by the time the person sees it again.
        var pending = take
        pending.waiting.isCopied = false
        takes.insert(pending, at: interrupted ? 0 : takes.endIndex)
        if takes.count > 10 { takes.removeFirst() }
    }

    mutating func next(blockIsFree: Bool) -> Take? {
        guard blockIsFree else {
            if !hasUnsaved { takes.removeAll() }
            return nil
        }
        return takes.isEmpty ? nil : takes.removeFirst()
    }
}

/// How a waiting take ended, or what a click or an order did.
enum TakeOutcome: Equatable {
    /// The words landed after waiting. `app` is where, when known.
    case pasted(into: String?)
    /// Put in although Ramble wasn't sure of the words: they can be taken back.
    case unsure
    /// The person chose Later, or pressed Escape. `chord` is the paste-last
    /// shortcut, when one is set. With no History copy the words last only
    /// until another take replaces them or Ramble quits.
    case kept(inHistory: Bool = true, chord: String?)
    /// The microphone was turned up from here, and how far.
    case louderMicrophone(String)
    /// One of the two switches was turned from somewhere else than its own place, by voice or in
    /// the menu. `hint` is worth a second line, once.
    case switched(SwitchMark, hint: String?)
    /// An AI app asked, and has the answer now. It stands in no window, so the words are shown once.
    case answered(String, words: String)

    /// Whether it is drawn, and how long.
    var topic: NoticeTopic {
        switch self {
        case .pasted: .pasted
        case .unsure: .guess
        case .kept: .saved
        case .louderMicrophone: .louderMicrophone
        case .switched(_, hint: nil): .switched
        case .switched: .switchedWithMore
        case .answered: .answered
        }
    }

    /// The sign beside a sentence. A switch has its own, and "Undo" says it alone.
    var glyph: StateGlyph? {
        if case .louderMicrophone = self { .kept } else { nil }
    }

    /// What stands on the block, or `nil` where only a button does.
    var title: String? {
        switch self {
        case .pasted, .unsure, .kept: nil
        case let .louderMicrophone(told): told
        case let .switched(mark, _): mark.sentence
        case .answered: message
        }
    }

    /// The whole of it, for VoiceOver.
    var message: String {
        switch self {
        case let .pasted(app?): return L10n.tr("Pasted into %@.", app)
        case .pasted(nil), .unsure: return L10n.tr("Pasted.")
        case let .kept(true, chord?): return L10n.mac("Saved in Ramble. %@ pastes it.", chord)
        case .kept(true, nil): return L10n.mac("Saved in Ramble.")
        case let .kept(false, chord?): return L10n.tr("%@ pastes it until you quit.", chord)
        case .kept(false, nil): return L10n.tr("You can paste it from the menu, until you quit Ramble.")
        case let .louderMicrophone(told): return told
        case let .switched(mark, hint): return [mark.sentence, hint].compactMap(\.self).joined(separator: " ")
        case let .answered(name, _): return L10n.mac("%@ has your answer.", name)
        }
    }
}

extension DictationHotkey {
    /// The key as it is drawn on a key cap: "Right ⌘".
    var shortTitle: String { shortTitle(language: nil) }

    func shortTitle(language: AppLanguage?) -> String {
        switch self {
        case .fn: return "Fn"
        case .rightCommand: return L10n.tr("Right ⌘", language: language)
        case .rightOption: return L10n.tr("Right ⌥", language: language)
        case .leftControl: return L10n.tr("Left ⌃", language: language)
        case .leftCommand: return L10n.tr("Left ⌘", language: language)
        case .leftOption: return L10n.tr("Left ⌥", language: language)
        case .rightControl: return L10n.tr("Right ⌃", language: language)
        }
    }

    /// The full name inside a sentence: "Hold Right Command", «Удерживайте правый Command».
    var titleInSentence: String { WaitingWords.midSentence(title) }
}
