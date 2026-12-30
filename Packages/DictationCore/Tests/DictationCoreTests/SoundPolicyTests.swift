import XCTest
@testable import DictationCore

/// Sound means "look at me", and nothing else.
///
/// A dictation that works needs no sound: the panel already shows the
/// recording, and the text appearing at the cursor is the confirmation. A
/// chime on every start and every stop trains the person to ignore the one
/// case where a sound genuinely matters — the words did not reach the field.
/// So: a notice is surfaced ⟺ a sound plays. Silence means it worked.
@MainActor
final class SoundPolicyTests: XCTestCase {
    private actor AttentionSounds: Sounding {
        private(set) var plays = 0
        func playAttention() async { plays += 1 }
    }

    private var capture: ScriptedCapture!
    private var inserter: ScriptedInserter!
    private var overlay: CollectingOverlay!
    private var sounds: AttentionSounds!

    override func setUp() async throws {
        capture = ScriptedCapture()
        inserter = ScriptedInserter()
        overlay = CollectingOverlay()
        sounds = AttentionSounds()
    }

    private func makeController(
        recognized: String = "words",
        allowPressReturnCommand: Bool = false
    ) -> DictationController {
        DictationController(
            capture: capture,
            transcribe: { _ in
                ASRResult(text: recognized, audioDuration: 2, processingDuration: 0.1)
            },
            inserter: inserter,
            overlay: overlay,
            sounds: sounds,
            pipeline: { _ in TextPipeline(allowPressReturnCommand: allowPressReturnCommand) }
        )
    }

    private func runFullDictation(_ controller: DictationController) async {
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        for _ in 0..<200 where controller.state != .listening {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(5))
        }
        controller.stop()
        for _ in 0..<200 where controller.state != .idle {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(5))
        }
        // Let the serialized sound dispatcher drain any queued attention sound
        // before reading `sounds.plays` under heavy CI load.
        for _ in 0..<10 {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    /// Exactly one sound per session, no matter how many notices the failure
    /// path produces on the way out.
    func testOneSessionNeverSoundsTwice() async throws {
        let controller = makeController()
        await inserter.setInsertError(.targetUnavailable)
        await runFullDictation(controller)
        let first = await sounds.plays

        await inserter.setInsertError(nil)
        await runFullDictation(controller)
        let second = await sounds.plays

        XCTAssertEqual(first, 1)
        XCTAssertEqual(second, 1, "the healthy dictation that followed added nothing")
    }
}
