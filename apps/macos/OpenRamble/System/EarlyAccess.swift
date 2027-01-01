import DictationCore
import Foundation
import LocalASR

/// Something new that people may try before it is proven.
///
/// To add one: write it here as a `static let`, put it into `all`, and ask
/// `state.isTrying(.itsName)` where it does its work. The words go into the
/// Mac's glossary in every language. Once it is proven, or turned out to be a
/// bad idea, take it out here and it is gone from Settings.
struct Experiment: Identifiable, Sendable {
    /// Its name in the settings on the disk. It never changes, and a new
    /// experiment never takes over an old one's.
    let id: String
    let title: @Sendable (AppLanguage?) -> String
    /// What it does for the person, in one sentence.
    let sentence: @Sendable (AppLanguage?) -> String
    /// Whether it is on for whoever tries new things early, until they say
    /// otherwise. Only for what can lose nobody's words.
    let startsOn: Bool
    /// Whether only the person can say which of two they want. Everything else Ramble
    /// decides by itself, and nobody has to find a switch for it.
    var asksThePerson = false
    /// Whether everybody has it, in every version, and not only who tries new things
    /// early. Whoever once turned it off keeps it off, and finds its row in Settings.
    var isForEverybody = false
    /// Whether it lives on the three microphones that only a MacBook has, or on the lip
    /// reader, which is offered only beside them.
    var needsMacBook = false
    /// Whether "Only me" turns it on by itself. Whoever once chose, by the row in Settings, keeps
    /// what they chose, and while "Only me" is off it is as if this weren't here.
    var comesWithOnlyMe = false

    /// The small network aims the MacBook's three microphones at the person
    /// (`OreKeeper`), and an English whisper is read twice (`TwoReaders`). macOS gives the three
    /// when a take is over, for five minutes, so the first take after a pause has the ordinary
    /// microphone (`MicrophoneOwner`). It comes with "Only me": whoever wants nobody else's words
    /// shouldn't have to find a switch for it. In computed rooms it at least halves the wrong words
    /// beside louder people, in English and in Russian, and costs none in a quiet room.
    /// With "Only me" off everybody in the room is wanted, and it waits for the person.
    static let aimAtMe = Experiment(
        id: "aimAtMe",
        title: { L10n.mac("Aim the microphones at me", language: $0) },
        sentence: {
            L10n.mac(
                "Turns on together with “Only me”. When you dictate again within five minutes, your MacBook hears more of you and less of the room.",
                language: $0
            )
        },
        startsOn: false,
        isForEverybody: true,
        needsMacBook: true,
        comesWithOnlyMe: true
    )

    /// Whose whisper it is, heard from where it comes (`WhisperOwnerRule`).
    static let whisperOwner = Experiment(
        id: "whisperOwner",
        title: { L10n.mac("Leave out other people’s whispers", language: $0) },
        sentence: { L10n.mac("First add your voice and your whisper. Ramble also learns where you sit.", language: $0) },
        startsOn: false,
        needsMacBook: true
    )

    /// TheWhisper instead of GigaAM behind "More accurate Russian" (`TheWhisperEar`).
    /// People see it once its file has a public address, in an app that can read it.
    static let otherRussian = Experiment(
        id: "otherRussian",
        title: { L10n.mac("Another model for Russian", language: $0) },
        sentence: { L10n.mac("“More accurate Russian” then uses another speech model, TheWhisper.", language: $0) },
        startsOn: false,
        asksThePerson: true
    )

    /// "More accurate English" writes a whisper in Italian, German, French or Spanish,
    /// too (`WhisperTongue`).
    static let otherWhispers = Experiment(
        id: "otherWhispers",
        title: { L10n.mac("Whisper in other languages", language: $0) },
        sentence: {
            L10n.mac(
                "“More accurate English” then also understands whispers in Italian, German, French and Spanish. Add your whisper first.",
                language: $0
            )
        },
        startsOn: true
    )

    /// What this version leaves at rest: nothing. Nobody has what stands here and no page shows it,
    /// and what somebody chose before stays on the disk, so it is back by itself with the version
    /// that takes it out. Without the three microphones the lips are never asked, so "Read my lips"
    /// rests with them (`AppEnvironment.readsLips`).
    static let atRest: Set<String> = []

    /// What this version has, in the order of the page.
    /// Nobody sees a switch whose file this copy doesn't have.
    static let all: [Experiment] = (OreKeeper.bundledModelURL() == nil ? [] : [aimAtMe])
        + (OreWhisperOwner.bundledModelURL() == nil ? [] : [whisperOwner])
        + [otherWhispers]
        + (SecondEarModel.readsTheWhisper && VoicePackManifests.published.contains(.otherRussianHelper) ? [otherRussian] : [])
}

/// "Try new things early".
///
/// On, two things change. Sparkle may also offer the early versions, which stand
/// in the same feed under a channel of their own, and the experiments of this
/// version work. Off, only those do anything that are for everybody by now, and the
/// next normal version replaces the early one. So the same code makes both.
struct EarlyAccess: Equatable, Sendable {
    static let key = "triesNewThingsEarly"
    static let choicesKey = "experimentChoices"
    /// The name that the early versions carry in `docs/appcast.xml`.
    static let channel = "early"

    /// Early versions are built for Apple silicon only.
    static let isOffered: Bool = {
        #if arch(arm64)
        true
        #else
        false
        #endif
    }()

    var isOn = false
    /// What the person chose for single experiments, by their ids.
    var choices: [String: Bool] = [:]
    /// What nobody gets now, whatever they chose. It is never saved.
    var atRest: Set<String> = []

    init(isOn: Bool = false, choices: [String: Bool] = [:], atRest: Set<String> = []) {
        self.isOn = isOn
        self.choices = choices
        self.atRest = atRest
    }

    init(in defaults: UserDefaults, isOffered: Bool = Self.isOffered, atRest: Set<String> = Experiment.atRest) {
        isOn = isOffered && defaults.bool(forKey: Self.key)
        choices = defaults.dictionary(forKey: Self.choicesKey) as? [String: Bool] ?? [:]
        self.atRest = atRest
    }

    func save(in defaults: UserDefaults) {
        defaults.set(isOn, forKey: Self.key)
        defaults.set(choices, forKey: Self.choicesKey)
    }

    /// What was saved. Somebody who put an early version on this Mac by hand and
    /// never saw the switch would get no other one, so it turns on by itself
    /// then, once. Whoever turned it off keeps it off.
    static func atLaunch(
        in defaults: UserDefaults, build: String? = ownBuild, isOffered: Bool = Self.isOffered,
        atRest: Set<String> = Experiment.atRest
    ) -> EarlyAccess {
        if isOffered, defaults.object(forKey: key) == nil, isEarly(build: build) {
            defaults.set(true, forKey: key)
        }
        return EarlyAccess(in: defaults, isOffered: isOffered, atRest: atRest)
    }

    /// Early versions count in a second part, 153.1 and 153.2. The normal
    /// versions are 153 and 154, so the next one is always newer.
    static func isEarly(build: String?) -> Bool {
        build?.contains(".") ?? false
    }

    /// Nil in tests, where the running program is Apple's and has a number of
    /// its own.
    private static var ownBuild: String? {
        guard Bundle.main.bundleIdentifier == "is.waiwai.dictation" else { return nil }
        return Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
    }

    /// Where Sparkle may look besides the normal versions, which always count.
    var channels: Set<String> { isOn ? [Self.channel] : [] }

    /// The microphones ask the same from the saved settings, so it is decided only here.
    /// Intel Macs get none of it: nobody has timed it there.
    ///
    /// `onlyMe`: whether "Only me" works, switched on and with a voice that Ramble knows.
    func tries(
        _ experiment: Experiment, onlyMe: Bool = false, isOffered: Bool = Self.isOffered,
        isMacBook: Bool = ThisMac.isMacBook
    ) -> Bool {
        guard !atRest.contains(experiment.id), isOn || experiment.isForEverybody && isOffered else { return false }
        return choices[experiment.id]
            ?? (experiment.startsOn || experiment.comesWithOnlyMe && onlyMe && isOffered && isMacBook)
    }

    /// Which of them have a row under the switch: what the person once chose otherwise, so
    /// that it can be found again, what only they can choose, and what everybody has but
    /// waits until somebody switches it on. While the switch is off, Settings shows only
    /// those for everybody. Nobody finds a switch for microphones that this Mac hasn't got.
    func rows(of experiments: [Experiment] = Experiment.all, isMacBook: Bool = ThisMac.isMacBook) -> [Experiment] {
        experiments.filter { (isMacBook || !$0.needsMacBook) && !atRest.contains($0.id) }.filter {
            $0.asksThePerson || $0.isForEverybody && !$0.startsOn || (choices[$0.id] ?? $0.startsOn) != $0.startsOn
        }
    }

    /// The line under the switch, with these rows below it.
    func hint(rows: [Experiment], language: AppLanguage? = nil) -> String {
        !isOn || rows.allSatisfy(\.isForEverybody)
            ? L10n.mac("You get new features first. Some may not work well yet.", language: language)
            : L10n.mac("Early versions arrive as updates. Turning this off also turns off everything below.", language: language)
    }
}

/// How somebody says what worked. Ramble sends nothing: it opens a form in the
/// browser or a letter in the mail app, and the person writes and sends it.
enum EarlyFeedback {
    static let address = "hi@mikwiseman.com"

    /// The form is public, so the link carries nothing but the version.
    static func form(version: String) -> URL {
        RambleLinks.source.appending(path: "issues/new").appending(queryItems: [
            URLQueryItem(name: "template", value: "early.yml"),
            URLQueryItem(name: "version", value: version),
        ])
    }

    /// Under the empty lines stands what helps to understand the answer, in
    /// English because it is read by us. The person sees it and can delete it.
    static func letter(
        version: String, system: String, early: EarlyAccess, onlyMe: Bool = false,
        experiments: [Experiment] = Experiment.all
    ) -> URL {
        let facts = ["Ramble \(version), macOS \(system)"]
            + experiments.filter { !early.atRest.contains($0.id) }.map { "\($0.title(.english)): \(early.tries($0, onlyMe: onlyMe) ? "on" : "off")" }
        var letter = URLComponents()
        letter.scheme = "mailto"
        letter.path = address
        letter.queryItems = [
            URLQueryItem(name: "subject", value: "Ramble \(version)"),
            URLQueryItem(name: "body", value: (["", "", "", "--"] + facts).joined(separator: "\r\n")),
        ]
        // Made of parts that are always valid.
        return letter.url!
    }
}
