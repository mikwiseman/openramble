import AppKit
import LocalASR
import DictationCore
import SwiftUI
import XCTest

/// The menu bar icon is the only persistent presence of the application.
///
/// A picture without a description does not exist at all for a blind person:
/// VoiceOver must still describe the current state even though the branded
/// picture stays stable.
final class MenuBarStatusTests: XCTestCase {
    /// A meeting being recorded is the microphone capturing: it wears the
    /// recording mark (dot inside a ring, live red) and stays while a dictation
    /// is written down, because that microphone is still live.
    func testAMeetingRecordingShowsListeningAndSaysSo() {
        XCTAssertEqual(MenuBarStatus.activity(state: .idle, isRecordingMeeting: true), .recording)
        XCTAssertEqual(MenuBarStatus.activity(state: .preparing, isRecordingMeeting: true), .recording)
        XCTAssertEqual(MenuBarStatus.activity(state: .transcribing, isRecordingMeeting: true), .recording)
        XCTAssertEqual(MenuBarStatus.activity(state: .idle, isRecordingMeeting: false), .hidden)
        XCTAssertEqual(MenuBarStatus.picture(state: .transcribing, isRecordingMeeting: true), .recording)
        XCTAssertEqual(MenuBarStatus.picture(state: .listening, isRecordingMeeting: true), .listening)
        XCTAssertEqual(
            MenuBarStatus.accessibilityLabel(state: .idle, isDictationReady: true, isRecordingMeeting: true),
            "Ramble: recording"
        )
        XCTAssertEqual(
            MenuBarStatus.accessibilityLabel(
                state: .listening, isPaused: true, isDictationReady: true, isRecordingMeeting: true
            ),
            "Ramble: recording",
            "only the dictation rests"
        )
        XCTAssertEqual(
            MenuBarStatus.accessibilityLabel(state: .preparing, isPaused: true, isDictationReady: true),
            MenuBarStatus.accessibilityLabel(state: .listening, isPaused: true, isDictationReady: true),
            "paused before the microphone hears"
        )
        XCTAssertEqual(MenuBarStatus.recordingLine(isPaused: false, duration: 724), "Recording · 12:04")
        XCTAssertEqual(MenuBarStatus.recordingLine(isPaused: true, duration: 724), "Paused · 12:04")
        XCTAssertEqual(
            MenuBarStatus.recordingLine(isPaused: false, duration: 724, isDegraded: true),
            MenuBarStatus.recordingLine(isPaused: false, duration: 724) + " · " + L10n.mac("only your microphone")
        )
        XCTAssertEqual(
            MenuBarStatus.recordingLine(isPaused: false, duration: 724, microphoneMissing: true),
            "Recording · 12:04 · not your microphone"
        )
        XCTAssertEqual(
            MenuBarStatus.recordingLine(isPaused: false, duration: 724, isDegraded: true, microphoneMissing: true),
            "Recording · 12:04 · no sound coming in"
        )
    }

    /// A meeting whose other side is missing needs you: listening would say
    /// everything is fine.
    func testADegradedRecordingNeedsYou() {
        let line = MenuBarStatus.recordingLine(isPaused: false, duration: 724, isDegraded: true)
        let spoken = MenuBarStatus.accessibilityLabel(
            state: .idle, isDictationReady: true, isRecordingMeeting: true, recordingIsDegraded: true
        )
        XCTAssertTrue(line.contains("Mac") && spoken.contains("Mac"))
        XCTAssertFalse(line.contains("microphone"), "it can be off during a screen recording")
        XCTAssertEqual(
            MenuBarStatus.picture(state: .idle, isRecordingMeeting: true, recordingIsDegraded: true),
            .needsYou
        )
        XCTAssertEqual(MenuBarStatus.picture(state: .idle, isRecordingMeeting: true), .recording)
    }

    /// Six pictures across the six states, each distinct without colour.
    /// Done goes back to ready.
    func testOnePicturePerState() {
        XCTAssertEqual(MenuBarStatus.picture(state: .idle), .ready)
        XCTAssertEqual(MenuBarStatus.picture(state: .preparing), .turningOn, "turning on shows the neutral ring before audio flows")
        XCTAssertEqual(MenuBarStatus.picture(state: .listening), .listening)
        XCTAssertEqual(MenuBarStatus.picture(state: .idle, isRecordingMeeting: true), .recording)
        XCTAssertEqual(MenuBarStatus.picture(state: .transcribing), .writing)
        XCTAssertEqual(MenuBarStatus.picture(state: .inserting), .writing)
        XCTAssertEqual(MenuBarStatus.picture(state: .idle, needsAttention: true), .needsYou)
        // Needing you waits its turn: a live microphone or words being written
        // outrank it, and two signals at once would mean neither is readable.
        XCTAssertEqual(MenuBarStatus.picture(state: .listening, needsAttention: true), .listening)
        XCTAssertEqual(MenuBarStatus.picture(state: .transcribing, needsAttention: true), .writing)
    }

    /// Up to 0.77 the menu bar said "Listening" for as long as a hands-free dictation waited.
    func testAPausedDictationDoesNotSayListening() {
        XCTAssertEqual(MenuBarStatus.picture(state: .listening, isPaused: true), .turningOn, "the open ring")
        XCTAssertEqual(MenuBarStatus.accessibilityLabel(state: .listening, isPaused: true, isDictationReady: true), "Ramble: paused")
        XCTAssertEqual(
            MenuBarStatus.statusLine(
                state: .listening, isDictationReady: true, isHandsFreeActive: true, isPaused: true, hotkeyTitle: "Right Command"
            ),
            "Paused. Press Right Command to finish."
        )
        // A meeting goes on being recorded meanwhile.
        XCTAssertEqual(MenuBarStatus.picture(state: .listening, isPaused: true, isRecordingMeeting: true), .recording)
        // Its words are being written: the pause is over.
        XCTAssertEqual(MenuBarStatus.picture(state: .transcribing, isPaused: true), .writing)
        XCTAssertEqual(MenuBarStatus.accessibilityLabel(state: .transcribing, isPaused: true, isDictationReady: true), "Ramble: writing")
    }

    func testAPausedRecordingDoesNotClaimToBeCapturingOneSide() {
        XCTAssertEqual(
            MenuBarStatus.recordingLine(isPaused: true, duration: 724, isDegraded: true, microphoneMissing: true),
            "Paused · 12:04"
        )
    }

    func testScenario003() {
        let states: [DictationState] = [.idle, .preparing, .listening, .transcribing, .inserting]

        for state in states {
            for ready in [true, false] {
                let label = MenuBarStatus.accessibilityLabel(state: state, isDictationReady: ready)
                XCTAssertFalse(label.isEmpty)
                // There are a lot of icons in the menu bar: “recording in progress” without an owner
                // says nothing.
                XCTAssertTrue(label.hasPrefix("Ramble"), "'\(label)' does not name the application")
            }
        }
    }

    func testScenario004() {
        XCTAssertEqual(
            MenuBarStatus.accessibilityLabel(state: .listening, isDictationReady: true),
            "Ramble: listening"
        )
        XCTAssertEqual(
            MenuBarStatus.accessibilityLabel(state: .transcribing, isDictationReady: true),
            "Ramble: writing"
        )
        XCTAssertEqual(
            MenuBarStatus.accessibilityLabel(state: .idle, isDictationReady: false),
            "Ramble: setup needed"
        )
        XCTAssertEqual(
            MenuBarStatus.accessibilityLabel(state: .idle, isDictationReady: true),
            "Ramble: ready to dictate"
        )
    }

    /// The idle line teaches the one gesture the app has.
    func testScenario005() {
        XCTAssertEqual(
            MenuBarStatus.statusLine(state: .idle, isDictationReady: true, isHandsFreeActive: false, hotkeyTitle: "Right Command"),
            "Ready. Hold Right Command and speak."
        )
        XCTAssertEqual(
            MenuBarStatus.statusLine(
                state: .idle,
                isDictationReady: true,
                isHandsFreeActive: false,
                hotkeyTitle: "Right Command",
                voiceLockActive: true
            ),
            "Ready · Only me · Hold Right Command"
        )
        XCTAssertEqual(
            MenuBarStatus.statusLine(state: .idle, isDictationReady: false, isHandsFreeActive: false, hotkeyTitle: "Right Command"),
            "Setup needed"
        )
        XCTAssertEqual(
            MenuBarStatus.statusLine(state: .listening, isDictationReady: true, isHandsFreeActive: false, hotkeyTitle: "Fn (🌐)"),
            "Listening"
        )
        XCTAssertEqual(
            MenuBarStatus.statusLine(state: .inserting, isDictationReady: true, isHandsFreeActive: false, hotkeyTitle: "Fn (🌐)"),
            "Writing"
        )
        XCTAssertEqual(
            MenuBarStatus.statusLine(state: .preparing, isDictationReady: true, isHandsFreeActive: false, hotkeyTitle: "Fn (🌐)"),
            "Turning on the microphone"
        )
    }
}

/// Menu in the menu bar: what it offers about the model.
///
/// Previously, the menu knew one boolean about the model and offered “Download” even in the middle
/// loading: pressing went nowhere, and the status bar said “Need
/// setup”, without mentioning the ongoing download. Now the menu takes the same
/// six states, same as both screens.
@MainActor
final class MenuModelOfferTests: XCTestCase {
    private func status(for state: ModelState) -> ModelStatus {
        ModelStatus.make(state: state, place: .settings)
    }

    func testScenario006() {
        let model = status(for: .downloading(receivedBytes: 200_000_000, totalBytes: 483_105_645))

        XCTAssertFalse(
            model.actions.contains(.install),
            "Do not offer another installation while a download is already in progress."
        )
        XCTAssertNotNil(model.progressLabel, "The person should see that loading is in progress")
    }

    func testScenario007() {
        let model = status(for: .verifying(checked: 8, total: 21))

        XCTAssertFalse(model.actions.contains(.install))
        XCTAssertNotNil(model.progressLabel)
    }

    func testScenario008() {
        let model = status(for: .failed(.download("network unavailable")))

        XCTAssertTrue(model.actions.contains(.retry), "There must be a way out of the error")
    }

    func testScenario009() {
        let model = status(for: .notInstalled)

        XCTAssertTrue(model.actions.contains(.install))
    }

    /// The menu must name the actual remainder, and not the complete installation.
    ///
    /// After updating from a build without a prompt, you need to download ~103 MB, and the menu
    /// took the default volume and promised 586 - a five-fold error. According to this
    /// The numbers decide whether to use an expensive or slow network.
    func testScenario010() {
        let model = ModelStatus.make(
            state: .notInstalled,
            place: .settings,
            downloadMegabytes: 103
        )

        let title = model.title(for: .install)
        XCTAssertTrue(title.contains("103 MB"), "said: \(title)")
        XCTAssertFalse(title.contains("586"), "full volume instead of the remainder: \(title)")
    }
}

/// Mode without holding in the menu bar.
@MainActor
final class MenuHandsFreeLineTests: XCTestCase {
    func testScenario011() {
        let line = MenuBarStatus.statusLine(
            state: .listening,
            isDictationReady: true,
            isHandsFreeActive: true,
            hotkeyTitle: "Right Command"
        )

        XCTAssertTrue(
            line.contains("Right Command"),
            "The key is released, and the recording continues - the person must find out how to end it: \(line)"
        )
    }

    func testScenario012() {
        let line = MenuBarStatus.statusLine(
            state: .listening,
            isDictationReady: true,
            isHandsFreeActive: false,
            hotkeyTitle: "Right Command"
        )

        XCTAssertEqual(line, "Listening", "The key is pressed - there is nothing to explain")
    }
}

/// Undone work in the first menu line.
///
/// Dictation panel - toast for four seconds. The man who turned away
/// used to lose both the explanation and the knowledge that the recognized text
/// was still alive. The menu holds it as long as needed.
@MainActor
final class MenuRecoveryLineTests: XCTestCase {
    private let reason = "Didn't paste while Terminal protects typing."

    private func line(text: Bool = false) -> String {
        MenuBarStatus.statusLine(
            state: .idle,
            isDictationReady: true,
            isHandsFreeActive: false,
            hotkeyTitle: "Right Command",
            waitingLine: text ? reason : nil
        )
    }

    /// The menu repeats what the block where the person works already says,
    /// for whoever came to the menu first.
    func testScenario013() {
        XCTAssertEqual(line(text: true), reason)
    }

    func testScenario016() {
        XCTAssertEqual(line(), "Ready. Hold Right Command and speak.")
    }

    /// While the dictation is going on, the first line about it is: saved text
    /// will wait until it rests, but you can’t interrupt the live recording with it.
    func testScenario017() {
        let line = MenuBarStatus.statusLine(
            state: .listening,
            isDictationReady: true,
            isHandsFreeActive: false,
            hotkeyTitle: "Right Command",
            waitingLine: reason
        )

        XCTAssertEqual(line, "Listening")
    }
}

/// Recovery state in the stable menu bar identity.
@MainActor
final class MenuBarRecoveryStatusTests: XCTestCase {
    func testScenario021() {
        let label = MenuBarStatus.accessibilityLabel(
            state: .idle, isDictationReady: true, wordsAreWaiting: true
        )
        XCTAssertEqual(label, "Ramble: words waiting", "A picture without words does not exist for a blind person")
    }
}

/// The menu bar pictures.
final class MenuBarPictureTests: XCTestCase {
    /// The asset name is what the label looks up; a typo shows an empty icon.
    ///
    /// Loaded from this bundle rather than through `NSImage(named:)`, because
    /// these tests build without a host app — `Bundle.main` is then the xctest
    /// tool, and the lookup would fail for a reason that has nothing to do with
    /// whether the asset ships.
    func testOnlyRecordingUsesOriginalColors() throws {
        for picture in MenuBarPicture.allCases {
            let image = try XCTUnwrap(
                Bundle(for: MenuBarPictureTests.self).image(forResource: picture.assetName),
                "\(picture.assetName) must be in the bundle, or the menu bar goes blank"
            )
            XCTAssertEqual(image.isTemplate, !picture.usesOriginalColors)
        }
    }
}

final class MenuBarActivityTests: XCTestCase {
    /// The dot never lies: no signal until audio is actually captured.
    func testScenario032() {
        XCTAssertEqual(MenuBarStatus.activity(state: .idle), .hidden)
        XCTAssertEqual(MenuBarStatus.activity(state: .preparing), .hidden)
        XCTAssertEqual(MenuBarStatus.activity(state: .listening), .recording)
        XCTAssertEqual(MenuBarStatus.activity(state: .transcribing), .hidden)
        XCTAssertEqual(MenuBarStatus.activity(state: .inserting), .hidden)
    }

    func testScenario034() {
        XCTAssertEqual(
            MenuBarStatus.accessibilityLabel(
                state: .idle,
                isDictationReady: true
            ),
            "Ramble: ready to dictate"
        )
    }

    @MainActor
    func testScenario035() throws {
        let idle = try renderLabel(state: .idle)
        let preparing = try renderLabel(state: .preparing)
        let recovery = try renderLabel(state: .idle, wordsAreWaiting: true)
        let recording = try renderLabel(state: .listening)
        let processing = try renderLabel(state: .transcribing)

        XCTAssertNotEqual(preparing, idle, "turning on shows its own neutral ring before audio flows")
        XCTAssertNotEqual(preparing, recording, "turning on must not look like live capture")
        XCTAssertNotEqual(recovery, idle, "recovered work must remain visible after the capsule leaves")
        XCTAssertNotEqual(recording, idle, "listening must change the rendered label")
        XCTAssertNotEqual(processing, idle, "writing has its own picture")
        XCTAssertNotEqual(processing, recording)
    }

    @MainActor
    func testOnlyTheRecordingDotIsRed() throws {
        for state: DictationState in [.idle, .preparing, .listening, .transcribing] {
            let bitmap = try XCTUnwrap(NSBitmapImageRep(data: renderLabel(state: state)))
            var redPixels = 0
            for y in 0..<bitmap.pixelsHigh {
                for x in 0..<bitmap.pixelsWide {
                    guard let pixel = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                          pixel.alphaComponent > 0.5,
                          pixel.redComponent - pixel.greenComponent > 0.3 else { continue }
                    redPixels += 1
                }
            }
            XCTAssertEqual(redPixels > 0, state == .listening)
        }
        let meetingBitmap = try XCTUnwrap(NSBitmapImageRep(data: renderLabel(state: .idle, isRecordingMeeting: true)))
        var meetingRed = 0
        for y in 0..<meetingBitmap.pixelsHigh {
            for x in 0..<meetingBitmap.pixelsWide {
                guard let pixel = meetingBitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                      pixel.alphaComponent > 0.5,
                      pixel.redComponent - pixel.greenComponent > 0.3 else { continue }
                meetingRed += 1
            }
        }
        XCTAssertGreaterThan(meetingRed, 0, "recording a meeting uses the live red mark")
    }

    @MainActor
    func testScenario036() throws {
        let first = try renderLabel(state: .listening)
        let second = try renderLabel(state: .listening)

        XCTAssertEqual(first, second, "unchanged dictation state must render an identical status item")
    }

    @MainActor
    private func renderLabel(
        state: DictationState,
        wordsAreWaiting: Bool = false,
        isRecordingMeeting: Bool = false
    ) throws -> Data {
        let renderer = ImageRenderer(
            content: MenuBarLabel(
                state: state,
                isDictationReady: true,
                wordsAreWaiting: wordsAreWaiting,
                setupNeedsAttention: false,
                isRecordingMeeting: isRecordingMeeting
            )
            .frame(width: 22, height: 22)
        )
        renderer.scale = 2
        return try XCTUnwrap(renderer.nsImage?.tiffRepresentation)
    }
}

/// When does setup genuinely wait on the person.
///
/// True only for states a click can advance. Work in progress — downloads,
/// verification, repair, deletion — must not wear the attention dot, or people
/// learn to ignore it.
final class SetupAttentionTests: XCTestCase {
    private func needsAction(
        accessibility: AccessibilityPermissionState = .granted,
        microphone: Bool = true,
        model: ModelState = .ready(directory: URL(fileURLWithPath: "/tmp/model"))
    ) -> Bool {
        MenuBarStatus.setupNeedsUserAction(
            accessibilityState: accessibility,
            microphoneGranted: microphone,
            modelState: model
        )
    }

    func testScenario040() {
        XCTAssertFalse(needsAction(), "a fully set up app has nothing to ask")
    }

    func testScenario041() {
        XCTAssertTrue(needsAction(accessibility: .denied))
        XCTAssertTrue(needsAction(accessibility: .waitingForSettings))
        XCTAssertTrue(needsAction(accessibility: .failed("boom")))
        XCTAssertFalse(needsAction(accessibility: .repairing), "repair is running — nothing to click")
    }

    func testScenario042() {
        XCTAssertTrue(needsAction(microphone: false))
    }

    func testScenario043() {
        XCTAssertTrue(needsAction(model: .notInstalled))
        XCTAssertTrue(needsAction(model: .repairRequired("bad file")))
        XCTAssertTrue(needsAction(model: .failed(.download("offline"))))
        XCTAssertFalse(needsAction(model: .downloading(receivedBytes: 1, totalBytes: 2)))
        XCTAssertFalse(needsAction(model: .verifying(checked: 1, total: 2)))
        XCTAssertFalse(needsAction(model: .deleting))
    }

    /// Another account on the same Mac is never named as the one that protects typing.
    func testOnlyThePersonsOwnSessionTellsWhoProtectsTyping() {
        let otherAccount: [String: Any] = [
            "kCGSSessionOnConsoleKey": false,
            "kCGSSessionUserIDKey": NSNumber(value: 502),
            "kCGSSessionSecureInputPID": NSNumber(value: 111),
        ]
        let wrongUID: [String: Any] = [
            "kCGSSessionOnConsoleKey": true,
            "kCGSSessionUserIDKey": NSNumber(value: 502),
            "kCGSSessionSecureInputPID": NSNumber(value: 222),
        ]
        let activeAccount: [String: Any] = [
            "kCGSSessionOnConsoleKey": true,
            "kCGSSessionUserIDKey": NSNumber(value: 501),
            "kCGSSessionSecureInputPID": NSNumber(value: 333),
        ]
        XCTAssertEqual(
            TypingProtection.consoleHolderPIDs(in: [otherAccount, wrongUID, activeAccount], currentUID: 501, selfPID: 999),
            [333]
        )
        XCTAssertEqual(
            TypingProtection.consoleHolderPIDs(in: [otherAccount, wrongUID], currentUID: 501, selfPID: 999),
            []
        )
    }
}
