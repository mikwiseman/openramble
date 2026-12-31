import Foundation
import XCTest
@testable import DictationCore

// MARK: - Seeded RNG

private struct ScriptRNG {
    var state: UInt64

    init(seed: UInt64) {
        self.state = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed &* 0x9E37_79B9_7F4A_7C15 &+ 1
    }

    mutating func next() -> UInt64 {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return state
    }

    mutating func int(_ upperBound: Int) -> Int {
        Int(next() % UInt64(upperBound))
    }

    mutating func bool(_ percent: Int = 50) -> Bool {
        int(100) < percent
    }

    mutating func pick<T>(_ choices: [T]) -> T {
        choices[int(choices.count)]
    }
}

/// Only synthetic audio and programs. All the transitions, recovery,
/// voice decisions, text processing and message priorities run in Core.
private struct Script: Equatable, CustomStringConvertible {
    enum Timing: String {
        case reading, pasting, separate
    }

    struct Take: Equatable, CustomStringConvertible {
        enum Mode: String, CaseIterable { case held, handsFree, promoted }
        enum Kind: String { case words, snippet, edit, blank, stranger, otherWhisper, failedPaste, unsure, cancel, lost }
        var mode: Mode = .held
        var kind: Kind = .words
        var pause = false
        var onlyMe = false
        var english = true
        var mic = "A"
        var app = "Letter"

        var description: String {
            [mode.rawValue, kind.rawValue, pause ? "pause/resume" : "", onlyMe ? "onlyMe" : "",
             english ? "en" : "ru", mic, app].filter { !$0.isEmpty }.joined(separator: "/")
        }

        func recognized(_ n: Int) -> String {
            switch kind {
            case .blank, .unsure: ""
            case .stranger, .otherWhisper: "Bystander \(n)."
            case .edit: "Translate this selection."
            case .snippet: "My link."
            default: english ? "Take \(n)." : "Запись \(n)."
            }
        }

        func output(_ n: Int) -> String {
            switch kind {
            case .snippet: "https://example.com/cal"
            case .edit: "Translated."
            case .unsure: "Whisper \(n)."
            default: recognized(n)
            }
        }
    }

    var timing: Timing
    var historyOff: Bool
    var sleep: Bool
    var busy: Bool
    var takes: [Take]

    var description: String {
        [timing.rawValue, historyOff ? "historyOff" : "", sleep ? "sleep/wake" : "", busy ? "busy" : ""]
            .filter { !$0.isEmpty }.joined(separator: " ") + " \(takes)"
    }

    init(seed: UInt64) {
        var rng = ScriptRNG(seed: seed)
        timing = rng.pick([.reading, .reading, .reading, .pasting, .separate])
        historyOff = rng.bool()
        sleep = rng.bool(20)
        busy = rng.bool(12)
        takes = []
        let retry = rng.bool(6)
        for i in 0..<(retry || rng.bool(75) ? 3 : 2) {
            var t = Take()
            t.mode = rng.pick(Take.Mode.allCases)
            t.pause = t.mode != .held && rng.bool(60)
            t.onlyMe = rng.bool()
            t.english = rng.bool()
            t.mic = rng.pick(["A", "B"])
            t.app = rng.pick(["Letter", "Chat", "Notes"])
            t.kind = rng.pick([.words, .words, .words, .snippet, .failedPaste, .stranger, .blank, .cancel])
            if i == 0 {
                if rng.bool(25) { t.kind = .edit }
                if timing == .pasting { t.kind = rng.pick([.words, .snippet, .edit]) }
                if timing == .reading && t.kind == .cancel { t.kind = .words }
                if timing == .separate && rng.bool(15) { t.kind = .lost }
            }
            if retry {
                timing = .separate
                busy = false
                t.kind = [.failedPaste, .unsure, .words][i]
                if i == 1 { t.onlyMe = true }
            }
            if t.kind == .edit { t.mode = .handsFree }
            takes.append(t)
        }
        // The ASR used speaker conditioning. A whispered mark can still
        // identify this as another person's voice after the next release.
        if timing == .reading && rng.bool(4) {
            takes[0].kind = .otherWhisper
            for i in takes.indices { takes[i].onlyMe = true }
        }
    }
}

@MainActor
private final class ScriptInserter: TextInserting {
    struct Paste: Equatable {
        let text: String
        let app: String?
    }
    nonisolated let front = MeasurementBox<TargetApplication>()
    nonisolated func frontmostApplication() -> TargetApplication? { front.get() }
    let gate = Gate()
    var blocksPaste = false
    var refused: Set<String> = []
    var attempted: [Paste] = []
    var landed: [Paste] = []
    var undone: [Paste] = []
    var clipboard = "Original"
    var collisions = 0

    func insert(_ text: String, into target: TargetApplication?) async throws {
        if clipboard != "Original" { collisions += 1 }
        let saved = clipboard
        clipboard = text
        defer { clipboard = saved }
        let paste = Paste(text: text, app: target?.localizedName)
        attempted.append(paste)
        if blocksPaste { await gate.pass() }
        try Task.checkCancellation()
        if refused.contains(text) { throw TextInsertionError.targetChanged }
        landed.append(paste)
    }

    func takeBack(from target: TargetApplication?, writtenAt: ContinuousClock.Instant) async throws {
        guard let last = landed.last, target == front.get(), target?.localizedName == last.app else {
            throw TextInsertionError.targetChanged
        }
        undone.append(last)
    }

    func pressReturn() async throws { throw TextInsertionError.targetChanged }
}

@MainActor
private final class ScriptPanel: OverlayPresenting {
    enum Saying: Equatable { case waiting(String), notice(NoticeTopic, earlier: Bool), undo }
    let gate = Gate()
    var busy = false
    var rule = SmallWindowRule<Saying>()
    var endings = 0
    var seen: [Saying] = []
    var covered = false
    var listening = 0

    func present(_ state: DictationState, elapsed: TimeInterval) async {
        if busy, state == .listening { await gate.pass() }
        switch state {
        case .preparing: rule.begin()
        case .listening: rule.begin(); listening += 1
        case .transcribing: rule.write()
        case .inserting: rule.insert()
        case .idle: rule.finish()
        }
    }

    func dismiss() async {
        rule.finish()
        endings += 1
    }

    func presentNotice(_ notice: DictationNotice) async {
        let said = Saying.notice(notice.topic, earlier: notice.isOfEarlierTake)
        seen.append(said)
        if notice.isOfEarlierTake {
            if notice.topic.outlastsTheNextTake {
                rule.owe(said, isPermanent: notice.topic.isPermanentLoss)
            }
        } else if notice.topic.place != .aloud {
            rule.say(said, notice.weight, ofThisTake: true)
            if rule.held != nil && rule.said?.saying == said && notice.weight < .failure { covered = true }
        }
    }

    /// Time out brief messages and explicitly answer each card.
    func settle() -> Bool {
        guard rule.take == .none, !covered else { return false }
        for _ in 0..<8 {
            guard let said = rule.said else { break }
            if case .waiting = said.saying { rule.release() } else { rule.end(said.id) }
        }
        return !rule.isShown && rule.held == nil
    }
}

private struct Fault: Error {
    let law: String
    let detail: String
    init(_ law: String, _ detail: String) { self.law = law; self.detail = detail }
}

@MainActor
private final class Walk {
    typealias Paste = ScriptInserter.Paste
    static let whisper = BlankWhisperTests.sound(breath: 0.01, voice: 0)
    let script: Script
    let capture = QueueCapture()
    let inserter = ScriptInserter()
    let panel = ScriptPanel()
    let reader = Gate()
    let clock = HandClock()
    let controller: DictationController
    var sessions: [DictationSessionID] = []
    var awake = 0
    var notices: [(DictationSessionID?, DictationNotice)] = []
    var saved: [FinishedTake] = []
    var refused: [Int] = []
    var undo: (DictationSessionID, TargetApplication?)?
    var onlyMe = false
    var mic = "A"
    var didEdit: [String] = []
    var probe: Script.Take { Script.Take(mic: "probe", app: "Probe") }

    nonisolated static func number(_ samples: [Float]) -> Int {
        let marker = samples.first ?? 0
        return Int((marker < 1 ? marker * 10_000 : marker).rounded())
    }

    init(_ script: Script) {
        self.script = script
        let takes = script.takes + [Script.Take()]
        panel.busy = script.busy
        inserter.blocksPaste = script.timing == .pasting
        controller = DictationController(
            capture: capture, transcribe: { _ in throw AudioCaptureError.notRecording },
            transcribeSamples: { [reader] samples in
                let n = Self.number(samples)
                guard (1...takes.count).contains(n) else { throw AudioCaptureError.notRecording }
                let take = takes[n - 1]
                if n == 1 { await reader.pass() }
                return ASRResult(
                    text: take.recognized(n), audioDuration: Double(samples.count) / 16_000,
                    processingDuration: 0, usedSpeakerConditioning: take.kind == .unsure || take.kind == .otherWhisper
                )
            },
            inserter: inserter, overlay: panel, sounds: FakeSounds(),
            pipeline: { _ in TextPipeline(snippets: [VoiceSnippet(trigger: "my link", expansion: "https://example.com/cal")]) },
            recoveryForegroundGrace: .seconds(20)
        )
        controller.takeClock = clock
        controller.historyEndsWithApp = { script.historyOff }
        controller.takeMicrophone = { [weak self] in self?.mic }
        controller.knowsVoice = { [weak self] in self?.onlyMe == true }
        controller.filterVoiceLockWords = { [weak self] _, read in
            guard let self, self.onlyMe else { return .passThrough(.profileNotReady) }
            guard let samples = await read() else { return .unavailable }
            let n = Self.number(samples)
            if (1...takes.count).contains(n), takes[n - 1].kind == .stranger {
                self.refused.append(n)
                return .suppressAll(score: 0.05)
            }
            return .passThrough(.speakerMatched)
        }
        if takes.first?.kind == .otherWhisper {
            controller.whisperVoice = { samples in
                guard Self.number(samples) == 1 else { return nil }
                let step = WhisperMode.Step(spokenLong: 0.1, whisperedLong: 0.1, loudness: 0, isVoiced: true)
                return LeadingEarSource.Voice(mark: [], lock: [], whisperSteps: Array(repeating: step, count: 50))
            }
        }
        controller.readWithoutVoiceLock = { samples, _ in
            let n = Self.number(samples)
            guard (1...takes.count).contains(n), takes[n - 1].kind == .unsure else { return nil }
            return takes[n - 1].output(n)
        }
        controller.onMicrophoneAwake = { [weak self] in self?.awake += 1 }
        controller.onFinishedTake = { [weak self] take in self?.saved.append(take); return true }
        controller.onNotice = { [weak self] notice in
            guard let self else { return }
            self.notices.append((self.controller.currentSessionID, notice))
            if let text = notice.recoverableText { self.panel.rule.hold(.waiting(text)) }
        }
        controller.onStateChange = { [weak self] state in
            if state == .idle { self?.controller.releaseDeliveredWords() }
        }
        controller.onUnsureWordsWritten = { [weak self] session, app in
            self?.undo = (session, app)
            self?.panel.rule.say(.undo, .quiet)
        }
    }

    /// The gates determine the interleaving. This backstop is solely for hangs.
    private func wait(_ step: String, _ ready: () async -> Bool) async throws {
        let limit = ContinuousClock.now + .seconds(3)
        while !(await ready()) {
            if ContinuousClock.now >= limit { throw Fault("e", "\(step) stuck in \(controller.state)") }
            await Task.yield()
        }
    }

    private func say(_ t: Script.Take, _ n: Int) async throws {
        let c = controller
        let app = TargetApplication(bundleIdentifier: "test.\(t.app)", processIdentifier: 1, localizedName: t.app)
        inserter.front.set(app)
        mic = t.mic
        if onlyMe != t.onlyMe { onlyMe = t.onlyMe; c.audienceChanged() }
        c.expectsEnglish = t.english
        if t.kind == .failedPaste { inserter.refused.insert(t.output(n)) }
        if t.kind == .lost { await capture.failNextFreeze() }
        if t.kind == .unsure || t.kind == .otherWhisper {
            var sound = Self.whisper
            sound[0] = Float(n) / 10_000
            if t.kind == .otherWhisper {
                await capture.whisper(sound, in: n, signs: AimSigns([0, 1, 0, 0, 0, 0]))
            } else {
                await capture.whisper(sound, in: n)
            }
        } else {
            await capture.setLength(0.45, ofTake: n)
        }
        if t.kind == .edit {
            c.transformBeforeInsert = { [weak self] text, _ in
                self?.didEdit.append(text)
                return "Translated."
            }
        }
        let previous = c.lastAdmission
        c.begin(handsFree: t.mode == .handsFree, isEnabled: true, isModelReady: true)
        guard let id = c.lastAdmission, id != previous else { throw Fault("d", "press \(n) refused") }
        sessions.append(id)
        try await wait("mic \(n)") { awake == n }
        if t.mode == .promoted { c.promoteToHandsFree() }
        if t.pause {
            guard c.setPaused(true), capture.paused.get() == true,
                  c.setPaused(false), capture.paused.get() == false else { throw Fault("d", "pause \(n)") }
        }
        if n == 1, script.busy { try await wait("busy panel") { await panel.gate.isWaitedAt } }
        if t.kind == .cancel {
            c.cancel()
            try await wait("abort \(n)") { await capture.aborted.contains(id) }
        } else {
            if t.mode == .held {
                let up = ContinuousClock.now
                c.stop(releasedAt: up, pressedAt: up - .seconds(1))
            } else {
                c.stopHandsFree()
            }
            if t.kind != .lost { try await wait("close \(n)") { await capture.closed.contains(id) } }
        }
    }

    private func finish(_ count: Int, after index: Int? = nil) async throws {
        try await wait("finish") { controller.state == .idle && !controller.isTakeWaiting }
        try await wait("window") { panel.endings >= count }
        if let index, script.takes[index].kind == .failedPaste {
            let text = script.takes[index].output(index + 1)
            guard panel.rule.said?.saying == .waiting(text) else { throw Fault("c", "missing paste card") }
        }
        if let index, script.takes[index].kind == .unsure {
            guard let (session, target) = undo, session == sessions[index],
                  let button = panel.rule.said, button.saying == .undo else { throw Fault("c", "missing Undo") }
            panel.rule.end(button.id)
            do { try await inserter.takeBack(from: target, writtenAt: controller.lastWordsWentInAt) }
            catch { throw Fault("a", "wrong Undo target") }
            undo = nil
        } else if undo != nil { throw Fault("c", "spurious Undo") }
        guard panel.endings == count, panel.settle(), !controller.isHandsFreeActive,
              controller.transformBeforeInsert == nil, await capture.owner == nil else {
            throw Fault("d", "end \(count) panel \(panel.endings) state \(panel.rule.take)")
        }
        guard inserter.collisions == 0, inserter.clipboard == "Original" else {
            throw Fault("f", "overlapping clipboard writes or missing restoration")
        }
    }

    private func play() async throws {
        await capture.varySound()
        let c = controller
        var endings = 0
        for (i, t) in script.takes.enumerated() {
            let n = i + 1
            try await say(t, n)
            if i == 0, t.kind != .cancel, t.kind != .lost {
                try await wait("reader") { await reader.isWaitedAt }
                if script.sleep {
                    // Host sleep with no open mic. Move the take's clock past
                    // its outstanding timers and wake before the paste.
                    c.cancelLipReadingCamera()
                    clock.advance(by: .seconds(60))
                    c.takeClock = ContinuousClock()
                    inserter.front.set(TargetApplication(bundleIdentifier: "test.Wake", processIdentifier: 9, localizedName: "Wake"))
                }
            }
            if script.timing == .pasting && i == 0 {
                await reader.open()
                try await wait("first paste") { await inserter.gate.isWaitedAt }
            }
            if script.timing == .separate {
                await reader.open()
                try await wait("separate") { c.state == .idle && !c.isTakeWaiting }
                if !script.busy {
                    endings += 1
                    try await finish(endings, after: i)
                }
            }
        }
        await reader.open()
        await inserter.gate.open()
        if script.busy {
            try await wait("busy endings") { c.state == .idle && !c.isTakeWaiting }
            await panel.gate.open()
        }
        endings = max(1, endings)
        try await finish(endings)
        try checkResults()
        let n = sessions.count + 1
        let before = inserter.landed
        try await say(probe, n)
        try await finish(endings + 1)
        guard inserter.landed == before + [Paste(text: probe.output(n), app: probe.app)] else {
            throw Fault("d", "follow-up missed")
        }
    }

    private func checkResults() throws {
        var attempts: [Paste] = [], landed: [Paste] = [], undone: [Paste] = []
        var expected: [NoticeTopic] = []
        var expectedIDs: [DictationSessionID] = []
        var refusedIDs: [Int] = []
        var edits: [String] = []
        for (i, take) in script.takes.enumerated() {
            let n = i + 1, session = sessions[i]
            if take.kind == .cancel { continue }
            // The post-hoc voice filter consults the current setting at
            // evaluation. The pending reader sees the last switch.
            let locked = script.timing == .separate || (i == 0 && script.timing == .pasting)
                ? take.onlyMe : onlyMe
            if take.kind != .lost {
                let rows = saved.filter { $0.session == session }
                guard rows.count == 1, rows.first?.microphone == take.mic else {
                    throw Fault("a", "wrong archive or mic for \(n): \(rows.map(\.microphone))")
                }
            }
            let paste = Paste(text: take.output(n), app: take.app)
            switch take.kind {
            case .lost: expected.append(.speechIsLost)
            case .blank: expected.append(.nothingRecognized)
            case .otherWhisper:
                guard !inserter.attempted.contains(paste), let row = saved.first(where: { $0.session == session }),
                      row.isOtherVoice, !script.historyOff || (row.text.isEmpty && row.words.isEmpty) else {
                    throw Fault("b", "whisper went through")
                }
                expected.append(.notYou)
            case .stranger where locked:
                expected.append(.notYou)
                refusedIDs.append(n)
            case .failedPaste:
                attempts.append(paste)
                expected.append(.notPasted)
                guard notices.contains(where: { $0.0 == session && $0.1.recoverableText == paste.text }) else {
                    throw Fault("c", "wrong retry \(n)")
                }
            default:
                if take.kind == .edit { edits.append(take.recognized(n)) }
                if take.kind == .unsure { undone.append(paste) }
                attempts.append(paste)
                landed.append(paste)
                continue
            }
            expectedIDs.append(session)
        }
        guard refused == refusedIDs, !refused.contains(where: { n in
            inserter.attempted.contains { $0.text.contains("Bystander \(n)") }
        }) else { throw Fault("b", "refused \(refused), expected \(refusedIDs), attempts \(inserter.attempted)") }
        guard attempts == inserter.attempted, landed == inserter.landed, undone == inserter.undone, edits == didEdit else {
            throw Fault("a", "expected \(attempts) landed \(inserter.landed) attempted \(inserter.attempted) edits \(didEdit)")
        }
        guard notices.map({ $0.0 }) == expectedIDs, notices.map({ $0.1.topic }) == expected else {
            throw Fault("c", "expected \(expected) got \(notices.map { $0.1.topic })")
        }
        if expected.contains(.speechIsLost), !panel.seen.contains(.notice(.speechIsLost, earlier: script.busy && sessions.count > 1)) {
            throw Fault("c", "lost notice \(panel.seen)")
        }
        if !script.busy, expected.count == 1, let topic = expected.first, let id = expectedIDs.first {
            let newer = zip(sessions, script.takes).contains { $0.0 > id && $0.1.kind != .cancel }
            let earlier = newer && script.timing != .separate
            guard panel.seen == [.notice(topic, earlier: earlier)] else {
                throw Fault("c", "expected \(topic) earlier \(earlier) got \(panel.seen)")
            }
        }
    }

    func run() async -> Fault? {
        do { try await play(); return nil }
        catch {
            controller.cancel()
            await reader.open()
            await inserter.gate.open()
            await panel.gate.open()
            return error as? Fault ?? Fault("d", "\(error)")
        }
    }
}

@MainActor
final class MultiTakeFuzzerTests: XCTestCase {
    /// Try every proper nonempty subsequence, shortest first. After dropping
    /// any optional event, try to shorten the sequence again.
    private func reduce(_ original: Script, fault: Fault) async -> Script {
        var best = original
        func fails(_ candidate: Script) async -> Bool {
            guard candidate != best, let first = candidate.takes.first else { return false }
            if first.kind == .otherWhisper && candidate.takes.contains(where: { !$0.onlyMe }) { return false }
            if first.kind == .edit && first.mode != .handsFree { return false }
            if candidate.timing == .pasting && ![.words, .edit, .snippet].contains(first.kind) { return false }
            if candidate.timing == .reading && [.cancel, .lost].contains(first.kind) { return false }
            if candidate.timing != .separate && candidate.takes.contains(where: { [.lost, .unsure].contains($0.kind) }) {
                return false
            }
            guard let result = await Walk(candidate).run() else { return false }
            return result.law == fault.law && result.detail.split(separator: " ").first == fault.detail.split(separator: " ").first
        }
        while true {
            let before = best
            let count = best.takes.count
            let masks = (1..<(1 << count) - 1).sorted { $0.nonzeroBitCount < $1.nonzeroBitCount }
            for mask in masks {
                var c = best
                c.takes = c.takes.enumerated().compactMap { mask & (1 << $0.offset) == 0 ? nil : $0.element }
                if await fails(c) { best = c; break }
            }
            for simplify: (inout Script) -> Void in [
                { $0.busy = false }, { $0.historyOff = false }, { $0.sleep = false }, { $0.timing = .separate }
            ] {
                var c = best
                simplify(&c)
                if await fails(c) { best = c }
            }
            for i in best.takes.indices {
                for simplify: (inout Script.Take) -> Void in [
                    { $0.pause = false }, { $0.mode = .held; $0.pause = false }, { $0.kind = .words },
                    { $0.onlyMe = false }, { $0.english = true }, { $0.mic = "A" }, { $0.app = "Letter" }
                ] {
                    var c = best
                    simplify(&c.takes[i])
                    if await fails(c) { best = c }
                }
            }
            if before == best { return best }
        }
    }

    /// The ordinary suite gets a small sample. Set MULTITAKE_SEED and
    /// MULTITAKE_COUNT for a campaign or to replay a single printed seed.
    func testSeededScripts() async {
        let env = ProcessInfo.processInfo.environment
        let first = env["MULTITAKE_SEED"].flatMap(UInt64.init) ?? 1
        let count = env["MULTITAKE_COUNT"].flatMap(Int.init) ?? 12
        var totals: [String: Int] = [:]
        guard count > 0 else { return XCTFail("MULTITAKE_COUNT must be positive") }
        for offset in 0..<count {
            let seed = first &+ UInt64(offset)
            let script = Script(seed: seed)
            print("SEED \(seed) \(script)")
            if let fault = await Walk(script).run() {
                let minimal = await reduce(script, fault: fault)
                print("REDUCED \(seed) \(fault.law) \(minimal)")
                XCTFail("seed \(seed) law \(fault.law) \(fault.detail) reduced \(minimal)")
            }
            func add(_ key: String, _ included: Bool) { if included { totals[key, default: 0] += 1 } }
            add("triple", script.takes.count == 3)
            add("pair", script.takes.count == 2)
            add(script.timing.rawValue, true)
            add("historyOff", script.historyOff)
            add("sleep", script.sleep && ![.cancel, .lost].contains(script.takes[0].kind))
            add("busy", script.busy)
            add("pauseSecondDuringFirst", script.timing != .separate && script.takes[1].pause)
            add("mixed", Set(script.takes.map { $0.mode == .held }).count > 1)
            add("switchOnlyMe", Set(script.takes.map(\.onlyMe)).count > 1)
            add("switchLanguage", Set(script.takes.map(\.english)).count > 1)
            add("switchMic", Set(script.takes.map(\.mic)).count > 1)
            add("switchApp", Set(script.takes.map(\.app)).count > 1)
            add("otherWhisper", script.takes.first?.kind == .otherWhisper)
            add("editFirst", script.takes.first?.kind == .edit)
            add("snippetFirst", script.takes.first?.kind == .snippet)
            add("failedUndoNew", script.takes.contains { $0.kind == .unsure })
        }
        print("COVER \(first) \(count) " + totals.keys.sorted().map { "\($0)=\(totals[$0]!)" }.joined(separator: " "))
    }
}
