import DictationCore
import Foundation
import Observation
import RambleCore

/// What the person's other devices share with this one, kept by the app.
@MainActor
public protocol SharedBook: AnyObject {
    /// Nothing when the dictionary could not be read. It is then written again
    /// from what the devices know together: an empty one would look like a person
    /// who took every word out.
    var sharedWords: [DictionaryReplacement]? { get }
    /// Nothing when the snippets could not be read.
    var sharedSnippets: [VoiceSnippet]? { get }
    var sharedNumbers: RambleStatsSnapshot { get }
    /// These are the words and snippets of this device now.
    func write(words: [DictionaryReplacement], snippets: [VoiceSnippet]?) throws
}

/// Connections to other devices. The app's is `Nearby`.
@MainActor
public protocol DevicesNetwork: AnyObject {
    func announce(_ text: [String: String])
    func call(_ call: Int64, name: String)
    func send(_ call: Int64, frame: Data)
    /// The next order or frame of this call may take so many seconds, and the
    /// frame may have so many bytes.
    func wait(_ call: Int64, seconds: Double, longest: Int)
    /// Close the call once everything is sent.
    func hang(_ call: Int64)
    /// Close the call now: it is a stranger's, and others need its place.
    func cut(_ call: Int64)
    func close()
}

/// What happened, in the words of `core/ramble-sync/src/circle.rs`.
public enum DeviceEvent: Sendable, Equatable {
    /// The app is running. A phone says so whenever the app is on the screen.
    case start
    /// The app is about to stop, or leaves the screen of a phone.
    case stop
    case adding(Bool)
    case add(id: String)
    case compared(same: Bool)
    case forget(id: String)
    case changed
    case noNetwork
    case found(name: String, text: [String: String])
    case gone(name: String)
    case called(Int64)
    case heard(Int64, frame: Data)
    case closed(Int64)
    /// Whether the person lets the app use the local network. Only this side
    /// knows about it: the core goes on looking, and finds the others as soon as
    /// they allow it.
    case permission(Bool)
}

/// What the page shows.
public struct DevicesView: Decodable, Sendable, Equatable {
    public struct Device: Decodable, Sendable, Equatable, Identifiable {
        public let id: String
        public let name: String
        /// `mac`, `iphone`, `ipad`, `android`, `windows` or `linux`.
        public let kind: String
        /// When it was last heard, in milliseconds since 1970.
        private let met: Double?

        public var lastSynced: Date? { met.map { Date(timeIntervalSince1970: $0 / 1_000) } }

        public init(id: String, name: String, kind: String, lastSynced: Date? = nil) {
            self.id = id
            self.name = name
            self.kind = kind
            met = lastSynced.map { $0.timeIntervalSince1970 * 1_000 }
        }
    }

    public struct Asking: Decodable, Sendable, Equatable {
        /// The name of the other device.
        public let name: String
        public let digits: String
        /// The person said yes here, and the other device has not said it yet.
        public let waits: Bool

        public init(name: String, digits: String, waits: Bool) {
            self.name = name
            self.digits = digits
            self.waits = waits
        }
    }

    public enum Trouble: String, Decodable, Sendable {
        case noNetwork, differed, needsUpdate, lost
    }

    public var devices: [Device]
    public var adding: Bool
    public var nearby: [Device]
    public var asking: Asking?
    /// Why the last try came to nothing.
    public var problem: Trouble?

    public init(
        devices: [Device] = [], adding: Bool = false, nearby: [Device] = [], asking: Asking? = nil,
        problem: Trouble? = nil
    ) {
        self.devices = devices
        self.adding = adding
        self.nearby = nearby
        self.asking = asking
        self.problem = problem
    }
}

/// One dictionary and one count of words on all devices of a person.
///
/// Whom to look for, whom to call and what to share is decided by
/// `ramble_sync::Circle`. This carries it out. Everything one event comes to is
/// done before the next one is looked at, which is why all of it is on the main
/// actor, where the app changes the dictionary too.
@MainActor
@Observable
public final class Devices {
    public private(set) var view = DevicesView()
    /// The numbers of all other devices together.
    public private(set) var others = RambleStatsSnapshot()
    /// The person has not allowed the local network, so no device can be found.
    public private(set) var isRefused = false

    @ObservationIgnored private let fileURL: URL
    @ObservationIgnored private let name: String
    @ObservationIgnored private let kind: String
    @ObservationIgnored private weak var book: (any SharedBook)?
    @ObservationIgnored private let open: (@escaping @MainActor (DeviceEvent) -> Void) throws -> any DevicesNetwork
    @ObservationIgnored private var circle: FfiDevices?
    @ObservationIgnored private var network: (any DevicesNetwork)?
    @ObservationIgnored private var settling: Task<Void, Never>?

    /// A list that is being typed is sent once.
    private static let settle: Duration = .seconds(3)

    /// `name` is what other devices call this one.
    public init(
        fileURL: URL, name: String, kind: String, book: any SharedBook,
        open: @escaping (@escaping @MainActor (DeviceEvent) -> Void) throws -> any DevicesNetwork
    ) {
        self.fileURL = fileURL
        self.name = name
        self.kind = kind
        self.book = book
        self.open = open
    }

    public func tell(_ event: DeviceEvent) {
        if case let .permission(isGiven) = event {
            isRefused = !isGiven
            return
        }
        guard let book else { return }
        let circle = circle ?? FfiDevices(book: read(), name: name, kind: kind)
        self.circle = circle
        let words = book.sharedWords
        let snippets = book.sharedSnippets
        let here = Here(
            words: words?.map(SharedWord.init), snippets: snippets?.map(SharedSnippet.init),
            numbers: SharedNumbers(book.sharedNumbers), now: UInt64(Date.now.timeIntervalSince1970 * 1_000)
        )
        let answer: Answer
        do {
            let said = try circle.tell(event: Self.json(Told(event)), here: Self.json(here))
            answer = try JSONDecoder().decode(Answer.self, from: Data(said.utf8))
            if let joined = answer.effects.last(where: { $0.t == "write" }), let shared = joined.words {
                // By name, so that a long dictionary does not hold up the main actor.
                let known = Dictionary((words ?? []).map { (plain($0.spoken), $0) }) { first, _ in first }
                let ids = Dictionary((snippets ?? []).map { (plain($0.trigger), $0.id) }) { first, _ in first }
                try book.write(
                    words: shared.map { $0.entry(knownAs: known) },
                    snippets: joined.snippets.map { $0.map { $0.entry(knownAs: ids) } }
                )
            }
        } catch {
            // Words that could not be written would look like words that were
            // taken out. So this device goes back to what was saved last, and is
            // quiet until the next start.
            startOver()
            return
        }
        if let saved = answer.book { keep(saved) }
        var isCutOff = false
        for effect in answer.effects {
            switch effect.t {
            case "open":
                do {
                    network = try open { [weak self] in self?.tell($0) }
                } catch {
                    isCutOff = true
                }
            case "close":
                network?.close()
                network = nil
                isRefused = false
            case "announce": network?.announce(effect.text ?? [:])
            case "call": network?.call(effect.call ?? 0, name: effect.name ?? "")
            case "send": network?.send(effect.call ?? 0, frame: effect.frame ?? Data())
            case "wait": network?.wait(effect.call ?? 0, seconds: effect.seconds ?? 0, longest: effect.longest ?? 0)
            case "hang": network?.hang(effect.call ?? 0)
            case "cut": network?.cut(effect.call ?? 0)
            case "again": if settling == nil { sayChanged(after: .seconds(effect.seconds ?? 60)) }
            default: break
            }
        }
        if view != answer.view { view = answer.view }
        let numbers = answer.others.snapshot
        if others != numbers { others = numbers }
        if isCutOff { tell(.noNetwork) }
    }

    /// Something here is different: the dictionary, or one more dictation is
    /// counted. The others hear about it once it has settled.
    public func touched() {
        settling?.cancel()
        settling = nil
        if !view.devices.isEmpty { sayChanged(after: Self.settle) }
    }

    private func sayChanged(after wait: Duration) {
        settling = Task { [weak self] in
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled else { return }
            self?.settling = nil
            self?.tell(.changed)
        }
    }

    private func startOver() {
        network?.close()
        network = nil
        circle = nil
        view.adding = false
        view.nearby = []
        view.asking = nil
    }

    // MARK: - What is kept

    private func read() -> String {
        (try? LocalFile.read(fileURL)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    /// The file holds keys: only this person may read it, and no backup takes it
    /// along to a second device, which would then be taken for this one.
    private func keep(_ saved: String) {
        let folder = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #if os(iOS)
        let options: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        #else
        let options: Data.WritingOptions = .atomic
        #endif
        guard (try? Data(saved.utf8).write(to: fileURL, options: options)) != nil else { return }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        #if canImport(Darwin)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var file = fileURL
        try? file.setResourceValues(values)
        #endif
    }

    private static func json(_ value: some Encodable) throws -> String {
        String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
    }
}

extension RambleStatsSnapshot {
    /// The numbers of two devices together, day by day.
    public static func + (one: Self, other: Self) -> Self {
        let days = Dictionary(grouping: one.dailyCounts + other.dailyCounts, by: \.dayKey)
        return RambleStatsSnapshot(
            totalTakes: one.totalTakes + other.totalTakes,
            totalWords: one.totalWords + other.totalWords,
            totalAudioSeconds: one.totalAudioSeconds + other.totalAudioSeconds,
            dailyCounts: days.keys.sorted().map { day in
                DailyRambleCounts(
                    dayKey: day,
                    takeCount: days[day, default: []].reduce(0) { $0 + $1.takeCount },
                    wordCount: days[day, default: []].reduce(0) { $0 + $1.wordCount }
                )
            }
        )
    }
}

// MARK: - As it is said to the core

/// An event in JSON. What it does not have is left out.
private struct Told: Encodable {
    var t: String
    var adding: Bool?
    var id: String?
    var same: Bool?
    var name: String?
    var text: [String: String]?
    var call: Int64?
    var frame: Data?

    init(_ event: DeviceEvent) {
        switch event {
        case .start: t = "start"
        case .stop: t = "stop"
        case let .adding(adding): (t, self.adding) = ("adding", adding)
        case let .add(id): (t, self.id) = ("add", id)
        case let .compared(same): (t, self.same) = ("compared", same)
        case let .forget(id): (t, self.id) = ("forget", id)
        case .changed: t = "changed"
        case .noNetwork: t = "noNetwork"
        case let .found(name, text): (t, self.name, self.text) = ("found", name, text)
        case let .gone(name): (t, self.name) = ("gone", name)
        case let .called(call): (t, self.call) = ("called", call)
        case let .heard(call, frame): (t, self.call, self.frame) = ("heard", call, frame)
        case let .closed(call): (t, self.call) = ("closed", call)
        case .permission: t = "permission"
        }
    }
}

private struct Here: Encodable {
    let words: [SharedWord]?
    let snippets: [SharedSnippet]?
    let numbers: SharedNumbers
    let now: UInt64
}

private struct Answer: Decodable {
    struct Effect: Decodable {
        let t: String
        let call: Int64?
        let name: String?
        let text: [String: String]?
        let frame: Data?
        let seconds: Double?
        let longest: Int?
        let words: [SharedWord]?
        let snippets: [SharedSnippet]?
    }

    let effects: [Effect]
    let view: DevicesView
    let others: SharedNumbers
    /// What to keep, as it is: only the core reads it.
    let book: String?
}

/// What was said, as two devices compare it.
private func plain(_ said: String) -> String { said.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }

private struct SharedWord: Codable {
    let spoken: String
    let written: String
    var inflects: Bool?
    var noAcousticBoost: Bool?
    var allowsPhoneticMatching: Bool?

    init(_ entry: DictionaryReplacement) {
        spoken = entry.spoken
        written = entry.written
        inflects = entry.inflects
        noAcousticBoost = entry.noAcousticBoost
        allowsPhoneticMatching = entry.allowsPhoneticMatching
    }

    /// A word that was here keeps its id.
    func entry(knownAs here: [String: DictionaryReplacement]) -> DictionaryReplacement {
        var entry = here[plain(spoken)] ?? DictionaryReplacement(spoken: spoken, written: written)
        entry.spoken = spoken
        entry.written = written
        entry.inflects = inflects ?? true
        entry.noAcousticBoost = noAcousticBoost ?? false
        entry.allowsPhoneticMatching = allowsPhoneticMatching ?? true
        return entry
    }
}

private struct SharedSnippet: Codable {
    let trigger: String
    let expansion: String

    init(_ snippet: VoiceSnippet) {
        trigger = snippet.trigger
        expansion = snippet.expansion
    }

    func entry(knownAs here: [String: UUID]) -> VoiceSnippet {
        VoiceSnippet(id: here[plain(trigger)] ?? UUID(), trigger: trigger, expansion: expansion)
    }
}

/// The counters as `ramble_history::stats` keeps them: a day is `20261222`.
private struct SharedNumbers: Codable {
    struct Day: Codable {
        let day: Int
        let words: Int
        let takes: Int
    }

    enum CodingKeys: String, CodingKey {
        case words = "total_words"
        case seconds = "total_speaking_seconds"
        case takes = "total_takes"
        case days = "daily_activity"
    }

    let words: Int
    let seconds: Double
    let takes: Int
    let days: [Day]

    init(_ snapshot: RambleStatsSnapshot) {
        words = snapshot.totalWords
        seconds = snapshot.totalAudioSeconds
        takes = snapshot.totalTakes
        days = snapshot.dailyCounts.compactMap { count in
            Int(count.dayKey.filter(\.isNumber)).map { Day(day: $0, words: count.wordCount, takes: count.takeCount) }
        }
    }

    var snapshot: RambleStatsSnapshot {
        RambleStatsSnapshot(
            totalTakes: takes, totalWords: words, totalAudioSeconds: seconds,
            dailyCounts: days.map {
                let key = String(format: "%04d-%02d-%02d", $0.day / 10_000, $0.day / 100 % 100, $0.day % 100)
                return DailyRambleCounts(dayKey: key, takeCount: $0.takes, wordCount: $0.words)
            }
        )
    }
}
