import Foundation

/// A recording on its way from the watch to the iPhone.
///
/// The file's name holds all that is known about it. So a recording is whole
/// the moment its file is there, and no list beside it can be lost or say
/// something else.
struct WatchClip: Equatable, Sendable, Identifiable {
    let id: UUID
    let recordedAt: Date

    /// A stream of short frames. A watch that runs out of power in the middle
    /// leaves a file that can still be read up to that moment.
    static let fileExtension = "aac"

    init(id: UUID = UUID(), recordedAt: Date = .now) {
        self.id = id
        // The name keeps milliseconds, and so does the clip.
        self.recordedAt = Date(timeIntervalSince1970: (recordedAt.timeIntervalSince1970 * 1000).rounded() / 1000)
    }

    init?(fileName: String) {
        let parts = fileName.split(separator: ".").first?.split(separator: "_") ?? []
        guard fileName.hasSuffix("." + Self.fileExtension), parts.count == 2,
              let milliseconds = Double(parts[0]), let id = UUID(uuidString: String(parts[1])) else { return nil }
        self.init(id: id, recordedAt: Date(timeIntervalSince1970: milliseconds / 1000))
    }

    var fileName: String {
        "\(Int64((recordedAt.timeIntervalSince1970 * 1000).rounded()))_\(id.uuidString).\(Self.fileExtension)"
    }

    /// What travels with the file: the system does not promise to keep its name.
    /// iPhone 1.10 reads only the last two, and knows a clip that comes twice
    /// by its number: the watch may have a newer version than the phone.
    var metadata: [String: Any] {
        ["name": fileName, "clipID": id.uuidString, "recordedAt": recordedAt.timeIntervalSince1970]
    }

    init?(metadata: [String: Any]?) {
        guard let name = metadata?["name"] as? String else { return nil }
        self.init(fileName: name)
    }
}

/// What the iPhone says about a clip. The watch deletes its own copy only
/// after `kept`.
enum WatchAnswer: Equatable, Sendable {
    /// The sound is saved on the iPhone. `writing` when its words follow.
    case kept(UUID, writing: Bool)
    case words(UUID, String)
    /// It was heard to the end, and there is nothing to read.
    case noWords(UUID)
    /// Voice Lock heard somebody else.
    case notYourVoice(UUID)

    /// More than anyone reads on a wrist, and far less than the system allows
    /// in one message. The iPhone has all of it.
    static let longestText = 4_000

    var id: UUID {
        switch self {
        case let .kept(id, _), let .words(id, _), let .noWords(id), let .notYourVoice(id): id
        }
    }

    var userInfo: [String: Any] {
        switch self {
        case let .kept(id, writing): ["id": id.uuidString, "kept": writing]
        case let .words(id, text):
            ["id": id.uuidString,
             "words": text.count > Self.longestText ? text.prefix(Self.longestText) + "…" : text]
        case let .noWords(id): ["id": id.uuidString, "words": ""]
        case let .notYourVoice(id): ["id": id.uuidString, "words": "", "voice": false]
        }
    }

    init?(userInfo: [String: Any]) {
        guard let id = (userInfo["id"] as? String).flatMap(UUID.init(uuidString:)) else { return nil }
        if let text = userInfo["words"] as? String {
            self = !text.isEmpty ? .words(id, text)
                : userInfo["voice"] as? Bool == false ? .notYourVoice(id) : .noWords(id)
        } else if let writing = userInfo["kept"] as? Bool {
            self = .kept(id, writing: writing)
        } else {
            return nil
        }
    }
}
