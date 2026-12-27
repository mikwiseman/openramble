import DictationAudio
import DictationCore
import Foundation

/// The recorder as the app sees it.
///
/// The seam that lets a test drive the whole recording flow — start, the
/// live timer, stop, filing — with no microphone, the way `AudioCapturing`
/// does it for dictation. Production is `MeetingCapture`; the test bundle
/// has a fake that answers instantly.
public protocol MeetingCapturing: Sendable {
    func start() async throws
    func pause() async throws
    func resume() async throws
    func stop() async throws -> MeetingCapture.Summary
    var frameCount: Int { get async }
    /// The input boundary, sampled on a change of audience.
    var recordedThrough: Int { get }
    func microphoneUIDs(in frames: Range<Int>) -> Set<String?>
    var state: MeetingCapture.State { get async }
    func health(of channel: MeetingChannel) async -> MeetingCapture.ChannelHealth
    func recoverMicrophone() async
    func recoverSystemAudio() async
}

extension MeetingCapture: MeetingCapturing {}

/// The audience of a voice note follows its sound, not the decoder's clock.
/// Boundaries include any input still waiting to be written. A segment spanning a switch has
/// to meet both choices. No audio or saved voice is held by this list.
struct NoteAudience {
    enum Requirement: Equatable {
        case everyone
        case owner(lesson: Int)
        case unavailable
    }

    private var changes: [(frame: Int, to: Requirement)] = []

    mutating func change(at frame: Int, to requirement: Requirement) {
        if changes.last?.frame == frame { changes.removeLast() }
        if (changes.last?.to ?? .everyone) != requirement {
            changes.append((frame, requirement))
        }
    }

    func requirement(for frames: Range<Int>) -> Requirement {
        var answer = Requirement.everyone
        for choice in changes.reversed() where choice.frame < frames.upperBound {
            if choice.to != .everyone {
                if answer != .everyone, answer != choice.to { return .unavailable }
                answer = choice.to
            }
            if choice.frame <= frames.lowerBound { break }
        }
        return answer
    }
}
