import DictationCore
import Foundation
import LocalASR
import VoiceLessons

/// What stays of the lessons beside the taught version itself: when the last
/// one was, how it went, and numbers. No dictation can be told from it.
struct LessonRecord: Codable, Equatable, Sendable {
    /// The SHA-256 of the speech model the lesson started from.
    var base: String
    var ended: Date
    /// The date of the newest dictation that a finished lesson had. Everything
    /// after it is new.
    var heard: Date?
    /// How the last one went. `nil` if it was stopped by hand.
    var last: LessonOutcome?
    /// The numbers behind the version in use.
    var better: LessonResult?

    /// Minutes the last lesson was short of.
    var missing: Double {
        if case let .tooLittle(minutes, needed) = last { return max(0, needed - minutes) }
        return 0
    }

    /// The record once a lesson has ended with `outcome`, or by hand with none.
    /// One that broke off taught nothing, so its dictations stay new. It still
    /// counts as this night's lesson: what fails once an evening is a pity, and
    /// what fails all night long warms the room.
    static func after(
        _ before: LessonRecord?, outcome: LessonOutcome?, base: String, newest: Date?, now: Date
    ) -> LessonRecord {
        let before = before?.base == base ? before : nil
        var record = LessonRecord(base: base, ended: now, heard: before?.heard, last: outcome, better: before?.better)
        switch outcome {
        case let .better(result):
            record.heard = newest
            record.better = result
        case .notBetter, .tooLittle:
            record.heard = newest
        case let .failed(reason):
            record.last = .failed(reason: code(reason))
        case nil:
            record.last = before?.last
        }
        return record
    }

    /// The part of a night that follows from the dictations and from this.
    static func fill(
        _ night: inout LessonNight, takes: [LessonTake], record: LessonRecord?, base: String?,
        personal: PersonalModel, now: Date
    ) {
        night.minutes = LessonChooser.minutes(takes)
        night.newMinutes = night.minutes
        night.missing = 0
        night.sinceLesson = record.map { max(0, now.timeIntervalSince($0.ended)) }
        guard let record, record.base == base else { return }
        // What was learned is gone or can't be used, so all of it is new again.
        if personal == .damaged || (personal == .none && record.better != nil) { return }
        night.missing = record.missing
        if let heard = record.heard { night.newMinutes = LessonChooser.minutes(takes.filter { $0.date > heard }) }
    }

    /// A reason goes into a log only if it is one short code. Anything longer
    /// could be a message of the system with a path in it.
    static func code(_ reason: String) -> String {
        let isCode = (1...40).contains(reason.utf8.count) && reason.utf8.allSatisfy {
            switch $0 {
            case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
                 UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "-"), UInt8(ascii: "_"): true
            default: false
            }
        }
        return isCode ? reason : "other"
    }
}

extension HistoryEntry {
    /// Even when Voice Lock filters the text, the sound can include other voices.
    var mayTeachOwner: Bool {
        unconfirmedWords == nil && isOtherVoice != true && isUnfinished != true && voiceLockDeviceKey == nil
            && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// The dictations a lesson gets.
enum LessonTakes {
    /// Those with words and with their sound still on the disk. One in Hebrew
    /// is written by another model, and the one that learns knows no Hebrew.
    static func from(
        _ entries: [HistoryEntry], sound: (HistoryEntry) -> URL?, seconds: (URL) -> Double?
    ) -> [LessonTake] {
        entries.compactMap { entry in
            guard entry.mayTeachOwner, !isHebrew(entry.language), let file = sound(entry) else { return nil }
            // Older entries don't say how long they are. The file does.
            guard let seconds = entry.durationSeconds ?? seconds(file), seconds > 0 else { return nil }
            return LessonTake(id: entry.id.uuidString, path: file.path, date: entry.date, seconds: seconds)
        }
    }

    private static func isHebrew(_ language: String?) -> Bool {
        let code = language?.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" }).first
        return code == "he" || code == "iw"
    }
}

/// Everything lessons need on the disk before the first one, shown as one
/// download: the teacher, and whatever is added beside it later.
struct LessonDownload: Equatable, Sendable {
    struct Part: Equatable, Sendable {
        var state: ModelState
        var bytes: Int64
    }

    var parts: [Part]

    var isReady: Bool { !parts.isEmpty && parts.allSatisfy(\.state.isReady) }
    /// What is still to be fetched.
    var missingBytes: Int64 { parts.reduce(0) { $0 + ($1.state.isReady ? 0 : $1.bytes) } }
    var missingMegabytes: Int { Int((missingBytes + 500_000) / 1_000_000) }

    /// How much of all of it is here, while something is being fetched.
    var share: Double? {
        let isMoving = parts.contains {
            switch $0.state {
            case .downloading, .verifying: true
            default: false
            }
        }
        guard isMoving else { return nil }
        let all = parts.reduce(0.0) { $0 + Double($1.bytes) }
        let here = parts.reduce(0.0) { sum, part in
            switch part.state {
            case .ready, .verifying: sum + Double(part.bytes)
            case let .downloading(received, _): sum + min(Double(received), Double(part.bytes))
            default: sum
            }
        }
        return all > 0 ? here / all : 0
    }

    var isVerifying: Bool {
        parts.contains { if case .verifying = $0.state { true } else { false } }
            && !parts.contains { if case .downloading = $0.state { true } else { false } }
    }

    var failure: ModelStoreError? {
        for part in parts {
            switch part.state {
            // Pressing Cancel is no failure.
            case .failed(.cancelled): continue
            case let .failed(error): return error
            case let .repairRequired(detail): return .repairRequired(detail)
            default: continue
            }
        }
        return nil
    }
}

extension LessonMessage.Step {
    /// How far a whole lesson is, 0 to 1. The steps are not equally long.
    func overall(_ share: Double) -> Double {
        let (start, length) = switch self {
        case .voices: (0.0, 0.05)
        case .teacher: (0.05, 0.25)
        case .lesson: (0.3, 0.6)
        case .test: (0.9, 0.1)
        }
        return start + length * min(max(share, 0), 1)
    }
}
