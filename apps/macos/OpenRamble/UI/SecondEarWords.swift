import DictationCore

/// What the second models are called, in Settings and on Home.
enum SecondEarWords {
    /// By what a person gets, not by what it is.
    static func title(for languages: [SecondEar.Language]) -> String {
        switch languages {
        case [.russian]: L10n.mac("More accurate Russian")
        case [.english]: L10n.mac("More accurate English")
        default: L10n.mac("More accurate Russian and English")
        }
    }

    static var whatItDoes: String {
        L10n.mac("A second speech model checks the words Ramble isn’t sure of. Your text comes a moment later.")
    }
}
