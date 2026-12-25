import DictationCore
import Foundation

/// Words that could not land, waiting where the person works.
///
/// A paste can fail for reasons the person can fix in a second: another app
/// protects typing, or focus is not in a text field. The words stay on the
/// take block, in full, with the reason in plain words and one action bound to
/// the dictation key. Nothing sends the person to the menu bar.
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
    }

    /// The words, as they would have been pasted.
    var words: String
    var cause: Cause
    /// The words are on the clipboard and wait for the person's own ⌘V.
    var isCopied = false
    /// History could not keep this take, so the block is the only place the
    /// words are. Said on the block, and Later does not claim otherwise.
    var isKeptNowhereElse = false
    /// Intentionally skipped. Not now remains available, even without a saved copy.
    var omittedFromHistory = false

    /// An actual storage failure needs attention. Dismiss is separate after Copy.
    var canKeepForLater: Bool { !isCopied && !isKeptNowhereElse }

    /// What else the person must know, or `nil`.
    var note: String? {
        isKeptNowhereElse ? L10n.mac("This dictation couldn’t be saved.") : nil
    }

    var action: Action {
        if case .typingProtected = cause { return .copy }
        return .paste
    }

    var glyph: StateGlyph { isCopied ? .copied : .waiting }

    /// The block says how to go on instead of what went wrong.
    var isLesson: Bool { isCopied && cause == .triedInRamble }

    /// Short secondary context beside "Copied" on the take block, or `nil`.
    var copiedDetail: String? {
        switch cause {
        case .noTextField:
            return L10n.tr("No text field")
        case .targetChanged:
            // A line of its own under "Copied", like the three beside it.
            let line = L10n.mac("The active app changed.")
            return line.hasSuffix(".") ? String(line.dropLast()) : line
        case let .typingProtected(holder?):
            return L10n.tr("%@ is blocking paste", holder)
        case .typingProtected(nil):
            return L10n.tr("Typing protected")
        case .typingWorksAgain, .notPasted, .triedInRamble:
            return nil
        }
    }

    /// Why, in about eight words. `key` is the dictation key's short name.
    func reason(key: String) -> String {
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
                return L10n.tr("Copied. Typing is protected here. Press ⌘V to paste.")
            case .targetChanged:
                return L10n.mac("The active app changed.") + " " + L10n.tr("Copied. Press ⌘V to paste.")
            case .typingWorksAgain, .notPasted:
                return L10n.tr("Copied. Press ⌘V to paste.")
            }
        }
        switch cause {
        case let .typingProtected(holder?):
            return L10n.tr("Didn’t paste: %@ is blocking paste.", holder)
        case .typingProtected(nil):
            return L10n.tr("Didn’t paste while typing is protected.")
        case .typingWorksAgain:
            return L10n.tr("Typing works again.")
        case .noTextField, .triedInRamble:
            return L10n.tr("No text field. Click one, then tap %@.", Self.midSentence(key))
        case .targetChanged:
            return L10n.mac("The active app changed.") + " " + L10n.tr("Not pasted.")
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
        }
    }

    /// The whole block, for VoiceOver: state, reason, then what the key does.
    /// Never the words themselves: they would be read aloud to the room.
    func accessibilityLabel(keyName: String, key: String) -> String {
        if isCopied { return reason(key: key) }
        let job = action == .copy
            ? L10n.tr("%@ copies.", keyName)
            : L10n.tr("%@ pastes.", keyName)
        return [L10n.tr("Your last dictation was not pasted."), reason(key: key), job].joined(separator: " ")
    }
}

/// How a waiting take ended, said once on the block before it leaves.
enum TakeOutcome: Equatable {
    /// The words landed after waiting. `app` is where, when known.
    case pasted(into: String?)
    /// The person chose Later, or pressed Escape. `chord` is the paste-last
    /// shortcut, when one is set. With no History copy the words last only
    /// until another take replaces them or Ramble quits.
    case kept(inHistory: Bool = true, chord: String?)

    /// Pasted and kept share the done sign. A take History could not keep needs the
    /// person before they quit, so it wears the needs-you sign.
    var glyph: StateGlyph {
        switch self {
        case .pasted: return .pasted
        case .kept(true, _): return .kept
        case .kept(false, _): return .attention
        }
    }

    /// What the capsule shows beside the done sign: "kept", "pasted". The
    /// rare take history could not keep says its sentence instead, because
    /// "kept" would not be true.
    var title: String {
        switch self {
        case .pasted: return LabelCase.text(L10n.mac("Pasted"))
        case .kept(true, _): return LabelCase.text(L10n.tr("Saved"))
        case .kept(false, _): return message
        }
    }

    /// The whole of it, for VoiceOver and for the rare sentence.
    var message: String {
        switch self {
        case let .pasted(app?): return L10n.tr("Pasted into %@.", app)
        case .pasted(nil): return L10n.tr("Pasted.")
        case let .kept(true, chord?): return L10n.mac("Saved in Ramble. %@ pastes it.", chord)
        case .kept(true, nil): return L10n.mac("Saved in Ramble.")
        case let .kept(false, chord?): return L10n.tr("%@ pastes it until you quit.", chord)
        case .kept(false, nil): return L10n.tr("The menu pastes it until you quit.")
        }
    }

    /// Long enough to read, short enough not to be in the way.
    var duration: Duration {
        switch self {
        case .pasted: return .milliseconds(700)
        case .kept: return .seconds(3)
        }
    }
}

extension DictationHotkey {
    /// The key as it is drawn on a key cap: "Right ⌘".
    var shortTitle: String {
        switch self {
        case .fn: return "Fn"
        case .rightCommand: return L10n.tr("Right ⌘")
        case .rightOption: return L10n.tr("Right ⌥")
        case .leftControl: return L10n.tr("Left ⌃")
        case .leftCommand: return L10n.tr("Left ⌘")
        case .leftOption: return L10n.tr("Left ⌥")
        case .rightControl: return L10n.tr("Right ⌃")
        }
    }

    /// The full name inside a sentence: "Hold Right Command", «Удерживайте правый Command».
    var titleInSentence: String { WaitingWords.midSentence(title) }
}
