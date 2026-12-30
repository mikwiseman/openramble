import DictationAudio
import DictationCore
import Foundation

/// Whether the other side of the call is actually being recorded.
///
/// A type and not a boolean, because a Core Audio process tap fails by
/// succeeding. Deny the permission, or send the output to AirPods, and the
/// tap is created without error and delivers silence for as long as anyone
/// cares to record. There is no error, no callback, and no way to ask. The
/// only evidence is sound arriving — so "are we capturing?" is an inference
/// from a clock and a peak, and an inference belongs in a table with tests,
/// not in a view.
///
/// The recorder plays a quarter second of an inaudible tone the moment the
/// tap starts (`SystemAudioProbe`). A tap that can hear anything hears that,
/// so the first three seconds decide the permission question; after that,
/// silence is just silence, and it has to be allowed to age before it means
/// anything: "no sound yet" and "no sound for two minutes" are the same
/// measurement and opposite meanings.
enum CaptureHealth: Equatable {
    /// Below macOS 14.2; the microphone is all there is.
    case unsupported
    /// A voice note. Not asked for, not a failure.
    case notRequested
    /// The tap just started and the probe has not had its three seconds.
    case verifying
    /// The probe was heard, or a voice was. Sound was arriving `secondsSinceSound` ago.
    case capturing(secondsSinceSound: TimeInterval)
    /// Not even the probe arrived: the permission was not granted, was granted
    /// to a process that has since to be relaunched, or the output route is
    /// one the tap cannot reach.
    case unheard(elapsed: TimeInterval)
    /// Sound arrived, then stopped for longer than a pause.
    case wentSilent(secondsSinceSound: TimeInterval)
    /// The tap could not be started at all.
    case unavailable(reason: String)

    static let probeGraceSeconds: TimeInterval = 3
    static let worrySeconds: TimeInterval = 60

    /// - Parameters:
    ///   - elapsed: seconds since the tap started or resumed.
    ///   - health: what the recorder has received on the system channel.
    static func make(
        isSupported: Bool,
        requested: Bool,
        startFailure: String?,
        elapsed: TimeInterval,
        health: MeetingCapture.ChannelHealth,
        now: ContinuousClock.Instant
    ) -> CaptureHealth {
        guard isSupported else { return .unsupported }
        guard requested else { return .notRequested }
        if let startFailure { return .unavailable(reason: startFailure) }
        if let lastAudible = health.lastAudibleAt {
            // The sources are deliberately stopped during a pause. That
            // wall-clock gap must not become a missing-audio warning on resume.
            let since = min(elapsed, seconds(from: lastAudible, to: now))
            return since >= worrySeconds ? .wentSilent(secondsSinceSound: since) : .capturing(secondsSinceSound: since)
        }
        return elapsed < probeGraceSeconds ? .verifying : .unheard(elapsed: elapsed)
    }

    private static func seconds(from instant: ContinuousClock.Instant, to now: ContinuousClock.Instant) -> TimeInterval {
        let duration = instant.duration(to: now)
        return Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }

    /// Never `.recording`: red is the microphone.
    var role: StatusColorRole? {
        switch self {
        case .unsupported, .notRequested: return nil
        case .verifying, .capturing: return .processing
        case .unheard, .wentSilent, .unavailable: return .attention
        }
    }

    /// Does the finished recording carry this mark forever?
    var marksRecordingDegraded: Bool {
        switch self {
        case .unheard, .unavailable, .wentSilent: return true
        case .unsupported, .notRequested, .verifying, .capturing: return false
        }
    }

    /// Nothing to say, or the one line worth saying.
    var title: String? {
        switch self {
        case .unsupported: return L10n.tr("This Mac can't record other apps' audio")
        case .notRequested, .verifying, .capturing: return nil
        case .unheard: return L10n.tr("Only your microphone is being recorded")
        case let .wentSilent(seconds): return L10n.tr("The others went quiet %@ ago", String(describing: RecordingTime.brief(seconds)))
        case .unavailable: return L10n.tr("Only your microphone is being recorded")
        }
    }

    var detail: String? {
        switch self {
        case .unsupported:
            return L10n.tr("Recording what you hear needs macOS 14.2 or later. Everything else works.")
        case .notRequested, .verifying, .capturing:
            return nil
        case .unheard:
            return L10n.tr("Ramble gets no sound from this Mac. Maybe it isn’t allowed yet: turn on System Audio Recording for Ramble, then open Ramble again. Or the sound goes to Bluetooth or AirPlay, which macOS can’t record.")
        case .wentSilent:
            return L10n.tr("There was sound before. Maybe you switched to other speakers or headphones.")
        case let .unavailable(reason):
            return reason
        }
    }

    /// What VoiceOver says when this state is first reached, if anything.
    var announcement: String? {
        switch self {
        case .unheard: return L10n.tr("The others in the call aren’t being recorded.")
        case .wentSilent: return L10n.tr("The others in the call went quiet.")
        case .capturing: return L10n.tr("The others in the call are being recorded.")
        case .unsupported, .notRequested, .verifying, .unavailable: return nil
        }
    }
}

/// Whether the microphone is actually being recorded.
///
/// The same inference as `CaptureHealth`, for the other channel. A second
/// `AVAudioEngine` tap — and a HAL I/O proc on a hogged device — fail by
/// succeeding: `start()` returns, buffers of zeros arrive, and the file
/// grows. There is no error. The only evidence is sound, and an inference
/// belongs in a table with tests, not in a view.
enum MicrophoneHealth: Equatable {
    /// Not recording.
    case idle
    /// Just started; silence for a moment is not yet a failure.
    case verifying
    /// Sound was arriving `secondsSinceSound` ago.
    case capturing(secondsSinceSound: TimeInterval)
    /// Never a sample above the audible floor.
    case unheard(elapsed: TimeInterval)
    /// Sound arrived, then stopped for longer than a pause.
    case wentSilent(secondsSinceSound: TimeInterval)
    /// The source could not be started at all.
    case unavailable(reason: String)

    static let graceSeconds: TimeInterval = CaptureHealth.probeGraceSeconds
    static let worrySeconds: TimeInterval = CaptureHealth.worrySeconds

    static func make(
        requested: Bool = true,
        startFailure: String?,
        elapsed: TimeInterval,
        health: MeetingCapture.ChannelHealth,
        now: ContinuousClock.Instant
    ) -> MicrophoneHealth {
        if !requested { return .idle }
        if let startFailure { return .unavailable(reason: startFailure) }
        if let lastAudible = health.lastAudibleAt {
            let since = min(elapsed, seconds(from: lastAudible, to: now))
            return since >= worrySeconds ? .wentSilent(secondsSinceSound: since) : .capturing(secondsSinceSound: since)
        }
        return elapsed < graceSeconds ? .verifying : .unheard(elapsed: elapsed)
    }

    private static func seconds(from instant: ContinuousClock.Instant, to now: ContinuousClock.Instant) -> TimeInterval {
        let duration = instant.duration(to: now)
        return Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }

    var marksRecordingDegraded: Bool {
        switch self {
        case .unheard, .unavailable, .wentSilent: return true
        case .idle, .verifying, .capturing: return false
        }
    }

    var title: String? {
        switch self {
        case .idle, .verifying, .capturing: return nil
        case .unheard, .unavailable: return L10n.tr("Your microphone isn’t being recorded")
        case let .wentSilent(seconds): return L10n.tr("Your microphone went quiet %@ ago", String(describing: RecordingTime.brief(seconds)))
        }
    }

    var detail: String? {
        switch self {
        case .idle, .verifying, .capturing:
            return nil
        case .unheard:
            return L10n.tr("No sound comes from your microphone. Maybe another app is using it, or it’s muted. The others in the call are still being recorded.")
        case .wentSilent:
            return L10n.tr("There was sound before. Maybe the microphone changed, or another app is using it.")
        case let .unavailable(reason):
            return reason
        }
    }

    /// Capturing is the expected state — do not announce it. The missing
    /// microphone is the thing a blind person cannot see on a meter.
    var announcement: String? {
        switch self {
        case .unheard: return L10n.tr("Your microphone isn’t being recorded.")
        case .wentSilent: return L10n.tr("Your microphone went quiet.")
        case .idle, .verifying, .capturing, .unavailable: return nil
        }
    }
}

extension CaptureHealth {
    /// The recorder also uses these English diagnostics to choose a fallback.
    /// Translate only at presentation, off the audio thread. Pass system errors through.
    static func localizedDetail(_ reason: String, language: AppLanguage = L10n.shared.language) -> String {
        guard language != .english else { return reason }

        // The printed AudioCaptureError escapes apostrophes inside its quoted reason.
        let detail = reason.wholeMatch(of: #/unsupportedAudioFormat\("([^"]+)"\)/#)
            .map { String($0.1).replacingOccurrences(of: "\\'", with: "'") } ?? reason
        switch detail {
        case "already running": return L10n.tr("already running", language: language)
        case "microphone unavailable": return L10n.tr("microphone unavailable", language: language)
        case "another app has exclusive access to the microphone":
            return L10n.tr("another app has exclusive access to the microphone", language: language)
        case "couldn't create the recording format":
            return L10n.tr("couldn't create the recording format", language: language)
        case "no input unit to choose a microphone on":
            return L10n.tr("no input unit to choose a microphone on", language: language)
        case "couldn't describe the tap's audio format":
            return L10n.tr("couldn't describe the tap's audio format", language: language)
        case "another audio disk write is still in progress":
            return L10n.tr("another audio disk write is still in progress", language: language)
        case "the audio disk queue couldn't keep up":
            return L10n.tr("the audio disk queue couldn't keep up", language: language)
        case "the microphone didn't provide Float32 PCM":
            return L10n.tr("the microphone didn't provide Float32 PCM", language: language)
        case "couldn't create a 16 kHz mono buffer":
            return L10n.tr("couldn't create a 16 kHz mono buffer", language: language)
        case "the converter rejected an audio frame":
            return L10n.tr("the converter rejected an audio frame", language: language)
        case "the converter didn't return Float32 PCM":
            return L10n.tr("the converter didn't return Float32 PCM", language: language)
        default: break
        }

        if let failure = detail.wholeMatch(of: #/audio conversion failed: (.+)/#) {
            return L10n.tr("audio conversion failed: %@", String(failure.1), language: language)
        }
        if let format = detail.wholeMatch(of: #/couldn't convert (\d+) Hz / (\d+) ch to 16 kHz mono/#) {
            return L10n.tr(
                "couldn't convert %@ Hz / %@ ch to 16 kHz mono",
                String(format.1), String(format.2), language: language
            )
        }
        guard let status = detail.wholeMatch(of: #/([^()]+) \((-?\d+)\)/#) else { return reason }
        let code = String(status.2)
        switch status.1 {
        case "the chosen microphone didn't accept the recording":
            return L10n.tr("the chosen microphone didn't accept the recording (%@)", code, language: language)
        case "the audio tap could not be created":
            return L10n.tr("the audio tap could not be created (%@)", code, language: language)
        case "the audio tap device could not be created":
            return L10n.tr("the audio tap device could not be created (%@)", code, language: language)
        case "the audio tap could not be read":
            return L10n.tr("the audio tap could not be read (%@)", code, language: language)
        case "the audio tap could not be started":
            return L10n.tr("the audio tap could not be started (%@)", code, language: language)
        default: return reason
        }
    }
}
