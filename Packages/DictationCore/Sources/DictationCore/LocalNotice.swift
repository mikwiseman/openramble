import Foundation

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

    /// `openramble listen --question` asks something. Its `object` is the id of the question, and the
    /// question itself lies in `QuestionPost`: every app on this Mac could hear it in here.
    public static let question = "is.waiwai.dictation.question"

    /// `openramble listen` ended for one request: refused, held, ended without an
    /// entry, or filed. Its `object` carries only the request ID, status, and an
    /// optional History entry ID — never dictated text or paths.
    public static let listenCompleted = "is.waiwai.dictation.listenCompleted"

    /// A dictation is in History. Its `object` is the id of the entry, never the text.
    public static let dictationCompleted = "is.waiwai.dictation.dictationCompleted"

    public enum ListenOutcome: Equatable, Sendable {
        case completed(entryID: UUID)
        case held(entryID: UUID?)
        case refused
        case endedWithoutEntry
    }

    public static func encodeListenOutcome(_ outcome: ListenOutcome, for requestID: String) -> String {
        switch outcome {
        case let .completed(entryID):
            return "\(requestID):completed:\(entryID.uuidString)"
        case let .held(entryID):
            return "\(requestID):held:\(entryID?.uuidString ?? "")"
        case .refused:
            return "\(requestID):refused"
        case .endedWithoutEntry:
            return "\(requestID):ended"
        }
    }

    public static func decodeListenOutcome(_ object: String?, for requestID: String) -> ListenOutcome? {
        guard let object, !requestID.isEmpty else { return nil }
        let prefix = requestID + ":"
        guard object.hasPrefix(prefix) else { return nil }
        let rest = object.dropFirst(prefix.count)
        if rest == "refused" { return .refused }
        if rest == "ended" { return .endedWithoutEntry }
        if rest.hasPrefix("completed:") {
            let raw = String(rest.dropFirst("completed:".count))
            guard let id = UUID(uuidString: raw) else { return nil }
            return .completed(entryID: id)
        }
        if rest.hasPrefix("held:") {
            let raw = String(rest.dropFirst("held:".count))
            if raw.isEmpty { return .held(entryID: nil) }
            guard let id = UUID(uuidString: raw) else { return nil }
            return .held(entryID: id)
        }
        return nil
    }
}
