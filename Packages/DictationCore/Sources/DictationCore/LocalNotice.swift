/// What the running Mac app and the `openramble` command line tool tell each
/// other. The system carries these notifications inside this Mac only, and none
/// of them holds dictated text.
public enum LocalNotice {
    /// The command line tool changed the dictionary: the app reads it again.
    public static let dictionaryChanged = "is.waiwai.dictation.dictionaryDidChange"

    /// A recording is written down, so automations on this Mac can go on.
    public static let recordingCompleted = "is.waiwai.dictation.recordingCompleted"

    /// `openramble listen` asks the app to begin a hands-free take.
    public static let listenRequest = "is.waiwai.dictation.listenRequest"

    /// A dictation is in History. Its `object` is the id of the entry, never the text.
    public static let dictationCompleted = "is.waiwai.dictation.dictationCompleted"
}
