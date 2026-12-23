import CoreGraphics
import DictationCore
import Foundation
import IOKit.ps
import IOKit.pwr_mgt
import LocalASR
import VoiceLessons

extension LessonCenter.Surroundings {
    /// This Mac, or `nil` where the app has no helper to learn with, or knows no
    /// clips of other people. Without them every lesson would fail, but only
    /// after the download of the teacher.
    @MainActor
    static func system() -> Self? {
        guard let program = LessonProcess.program, (try? ModelManifest.bundledLessonCompany()) != nil else { return nil }
        return Self(
            start: { try LessonProcess(program: program, job: $0) },
            night: { nightNow(disk: $0) },
            everyHour: { hourly($0) }
        )
    }

    private static func nightNow(disk: URL) -> LessonNight {
        var night = LessonNight()
        night.isOnCharger = IOPSGetTimeRemainingEstimate() == kIOPSTimeRemainingUnlimited
        night.isLowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        night.isHot = switch ProcessInfo.processInfo.thermalState {
        case .serious, .critical: true
        default: false
        }
        night.isWatched = isDisplayKeptOn
        night.sinceTouch = sinceTouch
        night.freeBytes = FreeSpace.bytes(at: disk)
        return night
    }

    /// Seconds since a key, the pointer or anything else was touched. Only how
    /// long ago, and never what: it needs no permission.
    private static var sinceTouch: TimeInterval {
        // kCGAnyInputEventType, which has no name in Swift.
        guard let anything = CGEventType(rawValue: ~0) else { return 0 }
        return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anything)
    }

    /// Whether an app asks macOS to leave the display on, as a film or a call does.
    private static var isDisplayKeptOn: Bool {
        var answer: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsStatus(&answer) == kIOReturnSuccess,
              let wishes = answer?.takeRetainedValue() as? [String: Int] else { return false }
        // kIOPMAssertionTypePreventUserIdleDisplaySleep
        return (wishes["PreventUserIdleDisplaySleep"] ?? 0) > 0
    }

    /// macOS picks the moment, when it costs least. It is only for a Mac whose
    /// display never goes dark; on any other the dark display says it sooner.
    private nonisolated static func hourly(_ look: @escaping @MainActor () -> Void) -> AnyObject? {
        let clock = NSBackgroundActivityScheduler(identifier: "is.waiwai.dictation.lessons")
        clock.repeats = true
        clock.interval = 3600
        clock.qualityOfService = .background
        clock.schedule { done in
            Task { @MainActor in look() }
            done(.finished)
        }
        return clock
    }
}
