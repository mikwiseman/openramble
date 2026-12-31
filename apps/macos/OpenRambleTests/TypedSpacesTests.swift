import AppKit
import Carbon.HIToolbox
import DictationCore
import XCTest

/// Somebody types in another program while a hands-free dictation runs.
@MainActor
final class TypedSpacesTests: XCTestCase {
    private var harness: AppHarness!

    override func setUp() async throws {
        harness = try AppHarness()
    }

    override func tearDown() async throws {
        harness.tearDown()
    }

    /// Up to 0.77 this came out as "prioritizeourbuild", and the dictation stood on pause.
    func testEverySpaceOfATypedLineReachesItsText() async throws {
        let state = try await handsFree()
        let keys = SystemSpacebarPauseInterceptor()
        keys.front = { (1, 3_600) }
        keys.onSpacebar = { state.handleHandsFreeSpacebar() }
        var now: TimeInterval = 1_000, text = ""
        func type(_ line: String, after wait: TimeInterval = 0.15) {
            for letter in line {
                now += wait
                switch keys.hears(PressedKey(letter == " " ? .space(isRepeat: false) : .writes), at: now) {
                case .passes: text.append(letter)
                case .isTaken: break
                case let .passesBehind(spaces): text += String(repeating: " ", count: spaces) + String(letter)
                }
            }
        }

        type("prioritize our build")
        XCTAssertEqual(text, "prioritize our build")
        XCTAssertFalse(state.isRamblePaused)
        XCTAssertTrue(state.ramblePauseState.pauseSpans.isEmpty, "not even for a moment")

        // A thought, and the line goes on with a space.
        now += 20
        type(" now")
        XCTAssertEqual(text, "prioritize our build now")
        XCTAssertFalse(state.isRamblePaused)

        // Alone it is the key for a pause.
        now += 20
        type(" ")
        XCTAssertTrue(state.isRamblePaused)
        XCTAssertEqual(text, "prioritize our build now")
        now += 20
        type(" ")
        XCTAssertFalse(state.isRamblePaused)

        // Another window came to the front in between: the letter has nothing to do with it.
        now += 20
        type(" ")
        keys.front = { (2, 3_600) }
        type("x")
        XCTAssertTrue(state.isRamblePaused)
        XCTAssertEqual(text, "prioritize our build nowx")

        // So has a click into another window of the same program.
        now += 20
        type(" ")
        XCTAssertFalse(state.isRamblePaused)
        keys.front = { (2, 0.05) }
        type("y")
        XCTAssertFalse(state.isRamblePaused)
        XCTAssertEqual(text, "prioritize our build nowxy")

        // And so have keys that nobody heard, because macOS had switched the listener off.
        keys.front = { (2, 3_600) }
        now += 20
        type(" ")
        XCTAssertTrue(state.isRamblePaused)
        keys.missedKeys()
        type("z")
        XCTAssertTrue(state.isRamblePaused)
        XCTAssertEqual(text, "prioritize our build nowxyz")
        state.cancelCurrentDictation()
    }

    /// The right button and a third one move the cursor, too.
    func testEveryButtonOfTheMouseCounts() {
        for button in [CGEventType.leftMouseDown, .rightMouseDown, .otherMouseDown] {
            XCTAssertEqual(SystemSpacebarPauseInterceptor.sinceClick { $0 == button ? 2 : 3_600 }, 2)
        }
    }

    func testTimeBetweenKeysIsWhenTheyWerePressed() throws {
        func afterSpace(
            spaceHandledAt start: TimeInterval = 10, letterAt time: CGEventTimestamp,
            handledAt now: TimeInterval, sinceClick: TimeInterval = 60
        ) throws -> PauseKey.Verdict {
            let keys = SystemSpacebarPauseInterceptor()
            keys.minds = { _ in true }
            keys.front = { (1, sinceClick) }
            keys.onSpacebar = { true }
            let space = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_Space), keyDown: true))
            space.flags = []
            space.timestamp = 10_000_000_000
            XCTAssertEqual(keys.hears(PressedKey(space), at: start), .isTaken)
            let letter = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_B), keyDown: true))
            letter.flags = []
            letter.keyboardSetUnicodeString(stringLength: 1, unicodeString: Array("b".utf16))
            letter.timestamp = time
            return keys.hears(PressedKey(letter), at: now)
        }

        // A short gap in the text, a longer one on the main thread.
        XCTAssertEqual(try afterSpace(letterAt: 10_900_000_000, handledAt: 11.1), .passesBehind(spaces: 1))
        // The opposite delay must leave a real pause in place.
        XCTAssertEqual(try afterSpace(spaceHandledAt: 10.2, letterAt: 11_100_000_000, handledAt: 11.1), .passes)
        // Click age is measured when the callback runs.
        XCTAssertEqual(try afterSpace(letterAt: 10_900_000_000, handledAt: 11.1, sinceClick: 1), .passes)
    }

    func testAKeyIsKnownByWhetherItWrites() throws {
        func press(_ code: Int, _ sign: String? = nil, _ held: CGEventFlags = []) throws -> PauseKey.Key {
            let event = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: true))
            event.flags = held
            if let sign { event.keyboardSetUnicodeString(stringLength: sign.utf16.count, unicodeString: Array(sign.utf16)) }
            return PressedKey(event).key
        }
        for sign in ["a", "я", "9", ".", "ø", "é"] {
            XCTAssertEqual(try press(kVK_ANSI_A, sign), .writes, sign)
            XCTAssertEqual(try press(kVK_ANSI_A, sign, .maskShift), .writes, sign)
            XCTAssertEqual(try press(kVK_ANSI_A, sign, .maskCommand), .other, "a shortcut")
        }
        XCTAssertEqual(try press(kVK_Return, "\r"), .other)
        XCTAssertEqual(try press(kVK_Delete, "\u{7F}"), .other)
        XCTAssertEqual(try press(kVK_JIS_Eisu), .other)
        XCTAssertEqual(try press(kVK_JIS_Kana), .other)
        XCTAssertEqual(try press(kVK_LeftArrow, "\u{F702}"), .other)
        XCTAssertEqual(try press(kVK_Space, " "), .space(isRepeat: false))
        XCTAssertEqual(try press(kVK_Space, " ", .maskCommand), .other, "Spotlight")
        XCTAssertEqual(try press(kVK_Space, "\u{A0}", .maskAlternate), .other, "a launcher")
        XCTAssertEqual(try press(kVK_Space, " ", .maskShift), .other, "a page up")
    }

    /// The real way: macOS itself, with somebody who types as fast as it can take it. The keys
    /// go past Ramble to a second tap that keeps them, so nothing is typed on this Mac.
    func testMacOSPutsTheSpaceInFrontOfTheLetter() async throws {
        guard AXIsProcessTrusted() else { throw XCTSkip("needs the permission for Accessibility") }
        let caught = CaughtKeys()
        defer { caught.stop() }
        // Without it the keys below would be typed into whatever is in front.
        guard caught.start() else { return XCTFail("a second tap") }
        let keys = SystemSpacebarPauseInterceptor()
        keys.minds = { _ in true }
        var isPaused = false
        keys.onSpacebar = {
            isPaused.toggle()
            return true
        }
        keys.setActive(true)
        defer { keys.stop() }
        for _ in 0..<20 {
            caught.codes = []
            for code in [kVK_Space, kVK_ANSI_B] {
                for isDown in [true, false] {
                    CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: isDown)?.post(tap: .cgSessionEventTap)
                }
            }
            for _ in 0..<12_000 where caught.codes.count < 2 { try await Task.sleep(for: .milliseconds(5)) }
            XCTAssertEqual(caught.codes, [kVK_Space, kVK_ANSI_B])
            XCTAssertFalse(isPaused)
            // The next Space stands alone again.
            keys.setActive(false)
            keys.setActive(true)
        }
    }

    private func handsFree() async throws -> AppState {
        try harness.installModelMarker()
        let state = harness.makeState()
        await state.refreshModelState()
        harness.monitor.onDoubleTap?()
        for _ in 0..<12_000 where !state.isHandsFreeActive || state.dictationState != .listening {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(state.dictationState, .listening)
        return state
    }
}

/// Stands behind every other tap and lets neither Space nor B through.
@MainActor
private final class CaughtKeys {
    var codes: [Int] = []
    private var tap: CFMachPort?, source: CFRunLoopSource?

    func start() -> Bool {
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue | 1 << CGEventType.keyUp.rawValue)
        tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .defaultTap, eventsOfInterest: mask,
            callback: { _, type, event, info in
                let code = Int(event.getIntegerValueField(.keyboardEventKeycode)), isDown = type == .keyDown
                guard let info, code == kVK_Space || code == kVK_ANSI_B else { return Unmanaged.passUnretained(event) }
                let caught = Unmanaged<CaughtKeys>.fromOpaque(info).takeUnretainedValue()
                MainActor.assumeIsolated { if isDown { caught.codes.append(code) } }
                return nil
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        )
        guard let tap else { return false }
        source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    func stop() {
        if let tap { CFMachPortInvalidate(tap) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        (tap, source) = (nil, nil)
    }
}
