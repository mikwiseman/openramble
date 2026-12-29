/// The language of the last dictation, kept while Ramble is closed.
///
/// A whisper beside others is often blank for the first recognizer. Then only this says whether the
/// English one and the lips are asked right away or their answer is a guess that has to be nearly
/// certain (`TwoReaders.isGuess`). Forgotten at every start, it made the first whispers after each
/// update the ones that Ramble believed least.
public enum LastLanguage: String, Sendable, CaseIterable {
    case english = "en", russian = "ru"
    /// Any language that has no second recognizer.
    case another

    /// From a label such as "en", "ru-RU" or "de" (`HistoryEntry.language`).
    public init(label: String) {
        let base = label.prefix { $0 != "-" && $0 != "_" }.lowercased()
        self = Self(rawValue: base) ?? .another
    }

    /// The one that a finished dictation confirms.
    public init(_ language: SecondEar.Language) {
        self = switch language {
        case .english: .english
        case .russian: .russian
        }
    }

    /// What the first dictation after a start expects.
    public struct AtTheStart: Sendable, Equatable {
        public let expectsEnglish: Bool
        /// The language somebody really spoke. Nil where nobody has dictated yet, or in another one.
        public let previous: SecondEar.Language?
    }

    /// - Parameters:
    ///   - kept: what was noted after the last dictation (`rawValue`). It is newer than History,
    ///     which may be off or hold nothing of the last one.
    ///   - newest: the label of the newest dictation in History. The first start of a version that
    ///     notes the language has nothing else.
    ///   - ramble: the language Ramble itself speaks: the one chosen in Settings, else the Mac's.
    public static func atTheStart(kept: String?, newest: String?, ramble: String) -> AtTheStart {
        guard let last = kept.flatMap(Self.init(rawValue:)) ?? newest.map(Self.init(label:)) else {
            return AtTheStart(expectsEnglish: Self(label: ramble) == .english, previous: nil)
        }
        let previous: SecondEar.Language? = switch last {
        case .english: .english
        case .russian: .russian
        case .another: nil
        }
        return AtTheStart(expectsEnglish: last == .english, previous: previous)
    }
}
