import DictationCore

extension HistoryEntry {
    /// What stands where the words would be when the take has none.
    var wordlessTitle: String {
        if isUnfinished == true { return L10n.mac("Not written down yet") }
        return isVoiceRefused == true ? L10n.tr("Your voice wasn’t heard") : L10n.tr("Nothing recognized")
    }
}
