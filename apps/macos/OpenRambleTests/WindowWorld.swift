import DictationAudio
import DictationCore
import Foundation

/// A made-up Ramble for the tests that show the one window: what was said and
/// its sound, a meeting, a dictionary and the numbers.
///
/// Somebody plans a small shop. Nobody said any of the words, and the sound is
/// made of sine waves. Everything lies in the harness's own folder and leaves
/// with it.
@MainActor
final class WindowWorld {
    enum Kind: Equatable {
        /// Three days of use.
        case ordinary
        /// The same as `ordinary`, after a year with Ramble.
        case wholeYear
        /// The same after months of talking at every hour, with whispers in them
        /// and with lips.
        case wellCounted
        /// Everything is allowed and here, and nothing was said yet.
        case firstDay
        /// Nothing is allowed yet, and the speech model is on its way.
        case firstRun
        /// The same as `ordinary`, with this many dictations.
        case large(Int)
    }

    /// What was said, by a short name.
    enum Said: Int, CaseIterable {
        case calm = 1, dinner, call, tests, feels
        case lease, train, food, trainInRussian
        case lamp, lampInRussian, draft, draftInRussian, calmInRussian
        /// The meeting, and a recording of one voice.
        case shop, talk

        var id: UUID { WindowWorld.id(rawValue) }
    }

    let harness: AppHarness
    let state: AppState

    /// `recognizer` takes the place of the engine, for a recording that writes
    /// its words while it runs. Without it a dictation still ends in words. `asShipped` leaves at
    /// rest what this version does; every other test has all of it.
    init(_ kind: Kind, recognizer: ReadinessControlledRecognizer? = nil, asShipped: Bool = false) async throws {
        let harness = try AppHarness()
        self.harness = harness
        if asShipped {
            harness.atRest = Experiment.atRest
            harness.lipReadingBuildEnabled = AppEnvironment.defaultLipReadingBuildEnabled
        }
        let isFirstRun = kind == .firstRun
        harness.permissions.microphoneGranted = !isFirstRun
        harness.permissions.accessibilityGranted = !isFirstRun
        // Granted, a page that shows the camera would open the real one.
        harness.screenCameraPermission = .notDetermined
        // Words that wait are looked at for longer than a person needs.
        harness.copiedDismissDelay = .seconds(600)
        harness.recognizer = recognizer
        harness.defaults.set(!isFirstRun, forKey: AppState.onboardingCompletedKey)
        harness.defaults.set(true, forKey: AppState.systemAudioIntroShownKey)
        harness.defaults.set(false, forKey: "coverHistoryText")
        if !isFirstRun {
            try harness.installModelMarker()
            try harness.installDiarizationModelMarker()
        }

        let paths = AppPaths(root: harness.root)
        switch kind {
        case .ordinary:
            try Self.fill(paths, with: Self.dictations())
        case .wholeYear:
            try Self.fill(paths, with: Self.dictations(), days: 365)
        case .wellCounted:
            try Self.fill(paths, with: Self.dictations() + Self.earlier(260), days: 365)
            let counted = try paths.support().appending(path: WhispersAndLipsStore.fileName)
            try WhispersAndLipsStore(fileURL: counted).save(Self.whispersAndLips())
        case let .large(count):
            try Self.fill(paths, with: Self.dictations(count))
        case .firstDay, .firstRun:
            break
        }

        state = harness.makeState()
        await state.refreshModelState()
        state.refreshPermissions()
        switch kind {
        case .ordinary, .wholeYear, .wellCounted, .large:
            // The newest word is the first of the page.
            for word in Self.words.reversed() { state.addDictionaryWord(written: word.written, heardAs: word.said) }
            state.addSnippet(trigger: "sign off", expansion: "Thank you, and see you on Thursday.")
            state.voiceLockProfiles = ["made-up": Self.voice]
            state.voiceLockEnabled = true
        case .firstRun:
            state.installModel()
        case .firstDay:
            break
        }
        if recognizer != nil {
            for _ in 0..<12_000 where !state.isEngineReady { try await Task.sleep(for: .milliseconds(5)) }
        }
    }

    func close() {
        // A download that is still held would look for its folder.
        harness.downloader.release()
        harness.tearDown()
    }

    // MARK: - What can happen in it

    /// A dictation whose window was closed before its words could land.
    func dictateIntoAClosedWindow() async throws {
        harness.transcription.text = "Please tell Maya the photos can wait until Thursday, but the text can’t."
        // The voice of a test is not the one that was taught.
        state.voiceLockEnabled = false
        await harness.inserter.setError(.targetChanged)
        harness.monitor.onPress?()
        try await Task.sleep(for: .milliseconds(150))
        harness.monitor.onRelease?()
        for _ in 0..<12_000 where state.waitingWords == nil || state.dictationState != .idle {
            try await Task.sleep(for: .milliseconds(5))
        }
        state.voiceLockEnabled = true
    }

    /// A recording that runs: `recognizer` writes these sentences for it.
    func startRecording(with recognizer: ReadinessControlledRecognizer) async throws {
        await recognizer.setNextSamples(Self.spoken.map { ASRResult(text: $0, audioDuration: 2, processingDuration: 0) })
        hearBothSides()
        state.startRecording(includingSystemAudio: true)
        for _ in 0..<12_000 where state.meetingState != .recording || state.liveRecording == nil {
            try await Task.sleep(for: .milliseconds(5))
        }
        guard let directory = harness.meetingCapture.directory else { return }
        let frames = 2 * MadeUpVoice.rate
        let writer = MeetingWriter(directory: directory)
        try writer.open()
        for index in Self.spoken.indices {
            try writer.append(
                microphone: MadeUpVoice.samples(seconds: 2, seed: UInt32(300 + index)),
                system: [Float](repeating: 0, count: frames)
            )
            harness.meetingCapture.emitSegment(
                MeetingSegmentRef(channel: .microphone, startFrame: index * frames, frameCount: frames)
            )
        }
        for _ in 0..<12_000 where state.liveTranscript.isEmpty || state.transcriptBacklogSeconds > 0 {
            try await Task.sleep(for: .milliseconds(5))
        }
        try writer.finish()
    }

    /// Sound arrives from the microphone and from the Mac at this moment, this
    /// loud. Without news of it for a while, the app says that it hears nothing.
    func hearBothSides(loud: Float = 0) {
        let now = ContinuousClock.now
        let healthy = MeetingCapture.ChannelHealth(
            everDeliveredBuffers: true, everDeliveredAudio: true, lastBlockAt: now, lastAudibleAt: now, lastNonZeroAt: now
        )
        harness.meetingCapture.microphoneHealth = healthy
        harness.meetingCapture.systemHealth = healthy
        harness.meetingCapture.onLevels?(MeetingCapture.Levels(microphone: loud, system: 0))
    }

    func endRecording() async throws {
        state.stopRecording()
        for _ in 0..<12_000 where state.meetingState != .idle { try await Task.sleep(for: .milliseconds(5)) }
    }

    // MARK: - What was said

    private struct Take {
        let said: Said
        let daysAgo: Int
        let hour: Int
        let minute: Int
        let seconds: Double
        let app: String
        let text: String
        var isPinned = false

        var isRussian: Bool { text.unicodeScalars.contains { (0x0400...0x04FF).contains($0.value) } }
    }

    private static let takes: [Take] = [
        Take(
            said: .calm, daysAgo: 0, hour: 9, minute: 57, seconds: 31, app: "Claude",
            text: "So, the shop window: I want it calm. One lamp, one chair and a small card with our hours, nothing else. The shelves at the back can wait, people look at them last, so books and tea may stand there together. Also look at it in the dark, because most people walk by in the evening. And ask Maya for the new photos before Thursday."
        ),
        Take(
            said: .dinner, daysAgo: 0, hour: 9, minute: 41, seconds: 5, app: "Messages",
            text: "Can we move dinner to seven? I’ll pick up the bread on my way home."
        ),
        Take(
            said: .call, daysAgo: 0, hour: 9, minute: 38, seconds: 6, app: "Telegram",
            text: "Давайте перенесём созвон на четверг, на одиннадцать утра."
        ),
        Take(
            said: .tests, daysAgo: 0, hour: 8, minute: 50, seconds: 12, app: "Terminal",
            text: "Run the tests again, and if the window test fails, show me only that one."
        ),
        Take(
            said: .feels, daysAgo: 0, hour: 8, minute: 31, seconds: 6, app: "Ramble",
            text: "This is how it feels. You hold the key, you talk, and the words are simply there."
        ),
        Take(
            said: .lease, daysAgo: 1, hour: 21, minute: 57, seconds: 14, app: "Mail",
            text: "We sign the lease on Thursday, with a deposit for two months. Please send me the papers the evening before."
        ),
        Take(
            said: .train, daysAgo: 1, hour: 13, minute: 15, seconds: 4, app: "Notes",
            text: "The train leaves at nine, platform four."
        ),
        Take(
            said: .food, daysAgo: 1, hour: 11, minute: 8, seconds: 9, app: "Notes",
            text: "Купить хлеб, сыр, лимоны и что-нибудь к чаю."
        ),
        Take(
            said: .trainInRussian, daysAgo: 1, hour: 10, minute: 52, seconds: 5, app: "Telegram",
            text: "Поезд отходит в девять, четвёртая платформа."
        ),
        Take(
            said: .lamp, daysAgo: 2, hour: 18, minute: 31, seconds: 18, app: "ChatGPT",
            text: "Give me three names for a lamp made of paper, short ones, easy to say in any language.",
            isPinned: true
        ),
        Take(
            said: .lampInRussian, daysAgo: 2, hour: 18, minute: 29, seconds: 7, app: "ChatGPT",
            text: "Придумай три имени для бумажной лампы, коротких."
        ),
        Take(
            said: .draft, daysAgo: 2, hour: 14, minute: 44, seconds: 7, app: "Mail",
            text: "The draft is ready. Please read the second page first."
        ),
        Take(
            said: .draftInRussian, daysAgo: 2, hour: 14, minute: 40, seconds: 6, app: "Mail",
            text: "Черновик готов. Сначала прочитай вторую страницу."
        ),
        Take(
            said: .calmInRussian, daysAgo: 2, hour: 9, minute: 12, seconds: 27, app: "Claude",
            text: "Витрина должна быть спокойной: одна лампа, одно кресло и карточка с часами работы. На полки в глубине смотрят в последнюю очередь, поэтому пусть там вместе стоят книги и чай. Посмотрите на неё в темноте: большинство проходит мимо вечером. И попросите у Майи новые фотографии до четверга."
        ),
    ]

    /// What Rewrite makes of the longest one, as an e-mail.
    static let letter = """
        Hi Maya,

        I would like the shop window to be calm: one lamp, one chair and a small card with our hours. Books and tea can stand together on the shelves at the back.

        Could you send me the new photos before Thursday?

        Thank you!
        """

    /// What is said into the recording that runs.
    private static let spoken = [
        "So, we open in May.",
        "One room, two big windows, and a long table where people can sit down with a cup of tea.",
        "Anna brings the lamps, and I paint the shelves.",
        "On the first day we bake something with cinnamon.",
        "Then the whole street smells of it, and people come in by themselves.",
    ]

    private static let words: [(said: String, written: String)] = [
        ("maya lindquist", "Maya Lindqvist"),
        ("click house", "ClickHouse"),
        ("honest font", "Onest"),
        ("vee zero", "v0"),
        ("лимасол", "Лимассол"),
        ("post gress", "Postgres"),
        ("open ramble", "OpenRamble"),
        ("my calendar", "cal.example.com/thirty-minutes"),
        ("my address", "12 Harbour Street, second door"),
    ]

    /// A voice that was taught: numbers that no voice has.
    private static let voice = VoiceLockProfile(
        embedding: [Float](repeating: 1 / 16, count: VoiceLockGate.embeddingDimension),
        enrolledSeconds: 15, sampleCount: 5, enrolledDeviceUID: nil
    )

    private static func dictations() -> [HistoryEntry] {
        takes.map { take in
            HistoryEntry(
                id: take.said.id,
                date: date(daysAgo: take.daysAgo, take.hour, take.minute),
                text: take.text,
                audioFileName: soundName(take.said),
                isKept: take.isPinned,
                durationSeconds: take.seconds,
                language: take.isRussian ? "ru" : "en",
                appName: take.app
            )
        }
    }

    /// The same takes over and over, one every two hours: a year and more.
    private static func dictations(_ count: Int) -> [HistoryEntry] {
        let first = dictations()
        guard let oldest = first.map(\.date).min(), count > first.count else { return Array(first.prefix(count)) }
        let older = (0..<(count - first.count)).map { index -> HistoryEntry in
            let take = takes[index % takes.count]
            return HistoryEntry(
                id: id(1_000 + index),
                date: oldest.addingTimeInterval(-7_200 * Double(index + 1)),
                text: take.text,
                audioFileName: soundName(take.said),
                durationSeconds: take.seconds,
                language: take.isRussian ? "ru" : "en",
                appName: take.app
            )
        }
        return first.sorted { $0.date > $1.date } + older
    }

    /// The same takes in the weeks before, spoken faster and slower and most of
    /// all in the late morning.
    private static func earlier(_ count: Int) -> [HistoryEntry] {
        var chance = MadeUpVoice.Chance(seed: 31)
        let hours = [0, 7, 8, 8, 9, 9, 9, 10, 10, 10, 10, 11, 11, 11, 11, 11, 12, 13, 14, 14, 15, 15, 16, 16, 17, 17, 18, 19, 21, 22, 23]
        return (0..<count).map { index in
            let take = takes[Int(chance.next() * Double(takes.count)) % takes.count]
            let words = RambleTakeMetrics.countWords(in: take.text)
            let pace = 112 + 66 * chance.next() + (index == 9 ? 52 : 0)
            return HistoryEntry(
                id: id(5_000 + index),
                date: date(daysAgo: 3 + index / 5, hours[Int(chance.next() * Double(hours.count)) % hours.count], index % 60),
                text: take.text,
                audioFileName: soundName(take.said),
                durationSeconds: Double(words) * 60 / pace,
                language: take.isRussian ? "ru" : "en",
                appName: take.app
            )
        }
        .sorted { $0.date > $1.date }
    }

    /// Whispers on some days of the last weeks, and forty dictations that were
    /// also read from the lips.
    private static func whispersAndLips() -> WhispersAndLips {
        var counted = WhispersAndLips()
        var chance = MadeUpVoice.Chance(seed: 32)
        for day in (0..<40).reversed() where chance.next() < 0.6 {
            let whisper = CountedSigns(
                words: 8 + Int(70 * chance.next()), isWhispered: true, lipWords: nil, date: date(daysAgo: day, 22, 10)
            )
            counted.add(whisper, id: nil)
        }
        for index in 0..<40 {
            let words = 9 + Int(62 * chance.next())
            let share = index % 4 == 1 ? 0 : 0.05 + 0.3 * chance.next()
            let look = CountedSigns(
                words: words, isWhispered: false, lipWords: Int(Double(words) * share), date: date(daysAgo: (39 - index) / 3, 11, 20)
            )
            counted.add(look, id: id(5_000 + index))
        }
        return counted
    }

    // MARK: - On disk

    private static func fill(_ paths: AppPaths, with dictations: [HistoryEntry], days: Int = days) throws {
        let support = try paths.support()
        let history = support.appending(path: "History", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: history, withIntermediateDirectories: true)
        try JSONEncoder().encode(dictations).write(to: history.appending(path: "history.json"))
        for take in takes {
            guard let sound = sounds[take.said] else { continue }
            try sound.write(to: history.appending(path: soundName(take.said)))
            let name = (soundName(take.said) as NSString).deletingPathExtension + ".words.json"
            try JSONEncoder().encode(times(of: take)).write(to: history.appending(path: name))
        }
        try JSONEncoder().encode(numbers(of: days)).write(to: support.appending(path: "ramble-stats.json"))
        try VoiceprintStore(fileURL: support.appending(path: "voiceprints.json")).save(["Anna", "Maya"].map {
            Voiceprint(name: $0, embedding: [Float](repeating: 1 / 16, count: VoiceLockGate.embeddingDimension))
        })

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode([Said.shop.id.uuidString: moments]).write(to: support.appending(path: "moment-flags.json"))
        try fileRecordings(MeetingStore(root: paths.recordings()))
    }

    /// The words one after another, a longer one for longer.
    private static func times(of take: Take) -> [WordTimestamp] {
        let words = take.text.split(separator: " ").map(String.init)
        let letters = words.reduce(0) { $0 + $1.count + 1 }
        var at = 0.15
        return words.map { word in
            let long = (take.seconds - 0.3) * Double(word.count + 1) / Double(max(1, letters))
            defer { at += long }
            return WordTimestamp(text: word, start: at, end: at + long * 0.9)
        }
    }

    // MARK: - The recordings

    /// 31 minutes and 40 seconds, as the design has it.
    private static let meetingSeconds = 1_900.0
    private static let talkSeconds = 48.0

    /// Two moments, in the third turn and in the last.
    private static let moments = MomentFlagTimeline(flags: [
        MomentFlag(offsetSeconds: meetingSeconds * 0.31),
        MomentFlag(offsetSeconds: meetingSeconds * 0.72),
    ])

    private static let meeting: [(isAnna: Bool, start: Double, end: Double, text: String)] = [
        (true, 4, 9, "Let’s start with the window: one lamp and one chair, nothing else."),
        (false, 22, 26, "Good. Then people see the lamp from across the street."),
        (true, 584, 599, "The lease stays as it is until March. After that they want ten percent more, so I would like to settle it before the holidays."),
        (false, 640, 654, "Then we meet at two on Thursday. And let’s agree now who picks up the keys, because last time we stood in front of the door for twenty minutes."),
        (true, 668, 672, "I pick them up. I am there at one anyway."),
        (false, 1_352, 1_355, "Thank you. What about the floor?"),
        (true, 1_362, 1_370, "The carpenter comes on Monday. He says the old boards can stay if we sand them twice."),
    ]

    private static func fileRecordings(_ store: MeetingStore) throws {
        let shop = MeetingRecordingMetadata(
            id: Said.shop.id,
            startedAt: date(daysAgo: 0, 9, 2),
            duration: meetingSeconds,
            title: "Plans for the new shop",
            microphoneEverDeliveredAudio: true,
            systemAudio: SystemAudioSummary(wasRequested: true, everDeliveredBuffers: true, everDeliveredAudio: true),
            endReason: .stoppedByUser,
            transcriptionState: .complete,
            summary: MeetingSummary(
                overview: "",
                decisions: ["One lamp and one chair in the window. The lease is settled before the holidays."],
                actionItems: ["Anna picks up the keys on Thursday at one. The carpenter comes on Monday."],
                openQuestions: ["Whether the old boards can stay."]
            ),
            speakerNames: ["Speaker 1": "Anna"]
        )
        let turns = meeting.map { turn in
            MeetingUtterance(
                channel: turn.isAnna ? .system : .microphone, start: turn.start, end: turn.end, text: turn.text,
                speakerID: turn.isAnna ? "Speaker 1" : nil
            )
        }
        try file(shop, turns: turns, sound: meetingSound, seed: 41, in: store)

        let talk = MeetingRecordingMetadata(
            id: Said.talk.id,
            startedAt: date(daysAgo: 1, 16, 20),
            duration: talkSeconds,
            title: "Interview with the carpenter",
            microphoneEverDeliveredAudio: true,
            systemAudio: SystemAudioSummary(wasRequested: false),
            endReason: .stoppedByUser,
            transcriptionState: .complete
        )
        let said = MeetingUtterance(
            channel: .microphone, start: 1, end: 8,
            text: "The old boards can stay if we sand them twice. I come on Monday."
        )
        try file(talk, turns: [said], sound: talkSound, seed: 42, in: store)
    }

    /// To keep the tests quick only the start of the meeting has a sound. After
    /// it the file goes on in silence, which takes no room on the disk.
    private static func file(
        _ recording: MeetingRecordingMetadata, turns: [MeetingUtterance], sound: Data, seed: UInt32, in store: MeetingStore
    ) throws {
        try store.write(recording)
        let frames = Int(recording.duration) * MadeUpVoice.rate
        try store.write(
            MeetingTranscript(utterances: turns, decodedFrames: [.microphone: frames, .system: frames]), for: recording.id
        )
        let directory = store.directory(for: recording.id)
        let audio = directory.appending(path: MeetingWriter.audioFileName)
        try sound.write(to: audio)
        let whole = try FileHandle(forWritingTo: audio)
        try whole.truncate(atOffset: UInt64(MadeUpVoice.head + MadeUpVoice.bytes(channels: 2, seconds: recording.duration)))
        try whole.close()

        let line = PeakFile(url: directory.appending(path: MeetingWriter.peaksFileName))
        try line.open()
        for moment in MadeUpVoice.loudness(seconds: recording.duration, seed: seed, isTalk: recording.isMeeting) {
            try line.append([moment.microphone, moment.system])
        }
        try line.close()
    }

    // MARK: - The numbers

    static let days = 56

    /// The words of each day up to today, 12,480 in all. The day before the last
    /// twelve has none. The same numbers as in the design, by the same rule.
    static let wordsOfDays: [Int] = {
        var chance = MadeUpVoice.Chance(seed: 21)
        var raw: [Double] = []
        for day in 0..<days {
            let isWeekend = day % 7 == 3 || day % 7 == 4
            let isFree = day == days - 13 || (isWeekend && day < days - 13 && chance.next() < 0.6)
            guard !isFree else {
                raw.append(0)
                continue
            }
            let much = 0.25 + chance.next() * 0.9
            let grown = 0.55 + Double(day) / Double(days) * 0.6
            raw.append(much * (isWeekend ? 0.45 : 1) * grown)
        }
        raw[days - 6] = 1.55
        raw[days - 1] = 0.5
        let sum = raw.reduce(0, +)
        var words = raw.map { Int(($0 / sum * 12_480).rounded()) }
        words[days - 1] += 12_480 - words.reduce(0, +)
        return words
    }()

    /// What was said before those days, from the first of them to the last: more
    /// from month to month, less at the weekend, and two weeks away.
    private static func olderDays(_ count: Int) -> [(words: Int, takes: Int)] {
        var chance = MadeUpVoice.Chance(seed: 22)
        return (0..<count).map { day in
            let isFree = (count - 130..<count - 116).contains(day) || chance.next() < (day % 7 < 2 ? 0.6 : 0.08)
            let words = (40 + 420 * chance.next()) * (0.4 + Double(day) / Double(count) * 0.6)
            let breath = 18 + 50 * chance.next()
            return isFree ? (0, 0) : (Int(words), max(1, Int(words / breath)))
        }
    }

    private static func numbers(of days: Int) -> RambleStatsSnapshot {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let today = calendar.startOfDay(for: .now)
        var counts: [DailyRambleCounts] = []
        // On some days a person says a little many times, on others a lot at
        // once: that is how deep the day bends.
        var chance = MadeUpVoice.Chance(seed: 4)
        let newer = wordsOfDays.map { words in
            (words: words, takes: max(1, Int(Double(words) / (15 + 70 * chance.next()))))
        }
        for (day, said) in (olderDays(days - Self.days) + newer).enumerated() where said.words > 0 {
            // Noon, so a clock that jumps for summer time stays inside the day.
            let date = calendar.date(byAdding: .day, value: day - (days - 1), to: today)?.addingTimeInterval(43_200) ?? today
            let parts = calendar.dateComponents([.year, .month, .day], from: date)
            let key = String(format: "%04d-%02d-%02d", parts.year ?? 2026, parts.month ?? 1, parts.day ?? 1)
            counts.append(DailyRambleCounts(dayKey: key, takeCount: said.takes, wordCount: said.words))
        }
        let words = counts.reduce(0) { $0 + $1.wordCount }
        return RambleStatsSnapshot(
            totalTakes: counts.reduce(0) { $0 + $1.takeCount },
            totalWords: words,
            // What makes it "3 h 44 min saved" of 12,480 words, as the design says.
            totalAudioSeconds: 688 * Double(words) / 12_480,
            dailyCounts: counts
        )
    }

    // MARK: - Helpers

    /// The same names in every run.
    nonisolated static func id(_ number: Int) -> UUID {
        let high = UInt8(truncatingIfNeeded: number >> 8)
        let low = UInt8(truncatingIfNeeded: number)
        return UUID(uuid: (0x0D, 0, 0, 0, 0, 0, 0x40, 0, 0x80, 0, 0, 0, 0, 0, high, low))
    }

    private static func soundName(_ said: Said) -> String { "\(said.id.uuidString).wav" }

    private static func date(daysAgo: Int, _ hour: Int, _ minute: Int) -> Date {
        let calendar = Calendar.current
        let day = calendar.date(byAdding: .day, value: -daysAgo, to: calendar.startOfDay(for: .now)) ?? .now
        return calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day) ?? day
    }

    /// Made once for all the tests.
    private static let sounds: [Said: Data] = {
        var sounds: [Said: Data] = [:]
        for take in takes {
            let voice = MadeUpVoice.samples(seconds: take.seconds, seed: UInt32(take.said.rawValue))
            sounds[take.said] = MadeUpVoice.wav([voice])
        }
        return sounds
    }()

    private static let meetingSound = MadeUpVoice.wav([
        MadeUpVoice.samples(seconds: 40, seed: 201), MadeUpVoice.samples(seconds: 40, seed: 202),
    ], lasting: meetingSeconds)

    private static let talkSound = MadeUpVoice.wav([
        MadeUpVoice.samples(seconds: talkSeconds, seed: 203),
        [Float](repeating: 0, count: Int(talkSeconds) * MadeUpVoice.rate),
    ])
}

/// Sound as loud as speech is, moment by moment: syllables in phrases, with a
/// breath between them. It says nothing and is nobody's voice.
enum MadeUpVoice {
    static let rate = 16_000

    /// A repeatable random number in 0..<1: every run makes the same sound.
    struct Chance {
        private var state: UInt32
        init(seed: UInt32) { state = seed }

        mutating func next() -> Double {
            state &+= 0x6d2b_79f5
            var mixed: UInt32 = (state ^ (state >> 15)) &* (1 | state)
            mixed = (mixed &+ ((mixed ^ (mixed >> 7)) &* (61 | mixed))) ^ mixed
            return Double(mixed ^ (mixed >> 14)) / 4_294_967_296
        }
    }

    static func samples(seconds: Double, seed: UInt32) -> [Float] {
        var chance = Chance(seed: seed)
        let count = Int(seconds * Double(rate))
        var sound = [Float](repeating: 0, count: count)
        let pitch = 105 + 60 * chance.next()
        var at = rate / 7
        while at < count {
            let syllables = 5 + Int(chance.next() * 9)
            for syllable in 0..<syllables where at < count {
                let long = Int((0.11 + 0.15 * chance.next()) * Double(rate))
                // A phrase gets quieter towards its end.
                let fall = 1 - 0.4 * Double(syllable) / Double(syllables)
                let loud = (0.25 + 0.6 * chance.next()) * fall
                let tone = pitch * (0.9 + 0.25 * chance.next()) * 2 * Double.pi / Double(rate)
                for step in 0..<min(long, count - at) {
                    let swell = sin(Double.pi * Double(step) / Double(long))
                    let turn = tone * Double(step)
                    let wave = 0.65 * sin(turn) + 0.35 * sin(turn * 3)
                    sound[at + step] = Float(loud * swell * wave)
                }
                at += long + rate / 50
            }
            at += Int((0.25 + 0.5 * chance.next()) * Double(rate))
        }
        return sound
    }

    /// The loudest sample of every tenth of a second. In a talk the two sides
    /// take turns.
    static func loudness(seconds: Double, seed: UInt32, isTalk: Bool) -> [(microphone: Float, system: Float)] {
        var chance = Chance(seed: seed)
        var line: [(microphone: Float, system: Float)] = []
        var phrase = 0, turn = 0
        var speaks = false, isOther = false
        var loud = 0.7
        for _ in 0..<Int(seconds * 10) {
            if phrase <= 0 {
                speaks.toggle()
                phrase = speaks ? 12 + Int(chance.next() * 28) : 3 + Int(chance.next() * 6)
                loud = 0.5 + 0.5 * chance.next()
            }
            if turn <= 0 {
                isOther.toggle()
                turn = 90 + Int(chance.next() * 240)
            }
            phrase -= 1
            turn -= 1
            let much = speaks ? min(1, max(0.14, loud * (0.5 + 0.62 * chance.next()))) : 0.01 + 0.02 * chance.next()
            let hears = isTalk && isOther
            line.append((microphone: hears ? 0.01 : Float(much), system: hears ? Float(much) : 0))
        }
        return line
    }

    /// What stands in a file before its sound.
    static let head = 44

    static func bytes(channels: Int, seconds: Double) -> Int { Int(seconds * Double(rate)) * channels * 2 }

    /// 16 kHz and 16 bits, one list of samples for each channel. The file may
    /// say that it lasts longer than they do.
    static func wav(_ channels: [[Float]], lasting seconds: Double? = nil) -> Data {
        let frames = channels.map(\.count).min() ?? 0
        var samples: [Int16] = []
        samples.reserveCapacity(frames * channels.count)
        for frame in 0..<frames {
            for channel in channels { samples.append(Int16(max(-1, min(1, channel[frame])) * 32_000).littleEndian) }
        }
        let bytes = UInt32(seconds.map { Self.bytes(channels: channels.count, seconds: $0) } ?? samples.count * 2)
        let width = UInt16(channels.count * 2)
        var data = Data()
        func put(_ text: String) { data.append(contentsOf: Array(text.utf8)) }
        func put32(_ value: UInt32) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        func put16(_ value: UInt16) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        put("RIFF"); put32(36 + bytes); put("WAVEfmt "); put32(16); put16(1); put16(UInt16(channels.count))
        put32(UInt32(rate)); put32(UInt32(rate) * UInt32(width)); put16(width); put16(16); put("data"); put32(bytes)
        samples.withUnsafeBytes { data.append(contentsOf: $0) }
        return data
    }
}
