import Foundation

// Standalone verifier for LipReadingPolicy + LipReadingPorts (compiled with
// swiftc alongside LipJoin.swift, LipReadingPorts.swift, LipReadingPolicy.swift).
// Provides a minimal DictationSessionID shim so standalone swiftc does not need
// DictationPorts.swift's full capture/overlay dependencies.
public struct DictationSessionID: Sendable, Hashable {
    public let rawValue = UUID()
    public init() {}
}

@main
struct CheckLipPolicy {
    static func main() {
        var failures = 0
        func check(_ ok: Bool, _ msg: String) {
            if !ok { print("FAIL: \(msg)"); failures += 1 }
        }
        let ready = LipReadingPolicy.Configuration(
            isSwitchOn: true,
            developerModelPath: "/Users/dev/local/flare-lips-q8.gguf",
            isModelFilePresent: true,
            isPlatformSupported: true
        )
        check(LipReadingPolicy.LocalModelPath("/opt/models/lips.gguf")?.path == "/opt/models/lips.gguf", "valid path")
        check(LipReadingPolicy.LocalModelPath("  /tmp/lips.gguf\n")?.path == "/tmp/lips.gguf", "trimmed path")
        check(LipReadingPolicy.LocalModelPath("https://huggingface.co/model.gguf") == nil, "reject https")
        check(LipReadingPolicy.LocalModelPath("http://example.com/lips.gguf") == nil, "reject http")
        check(LipReadingPolicy.LocalModelPath("file:///tmp/lips.gguf") == nil, "reject file URL")
        check(LipReadingPolicy.LocalModelPath("relative/lips.gguf") == nil, "reject relative")
        check(LipReadingPolicy.LocalModelPath("/tmp/../etc/passwd") == nil, "reject ..")
        check(LipReadingPolicy.LocalModelPath("/tmp/a\0b.gguf") == nil, "reject NUL")
        check(LipReadingPolicy.LocalModelPath("/") == nil, "reject root slash")
        check(LipReadingPolicy.LocalModelPath("/tmp/") == nil, "reject trailing slash")
        check(LipReadingPolicy.LocalModelPath(nil) == nil, "reject nil")
        check(LipReadingPolicy.LocalModelPath("   ") == nil, "reject whitespace")

        check(LipReadingPolicy.shouldCapture(.off) == .skip(.platformUnsupported), "off skips")
        check(LipReadingPolicy.shouldCapture(ready) == .capture, "ready captures")
        check(LipReadingPolicy.shouldCapture(.init(isSwitchOn: false, developerModelPath: "/tmp/a.gguf", isModelFilePresent: true, isPlatformSupported: true)) == .skip(.switchOff), "switchOff")
        check(LipReadingPolicy.shouldCapture(.init(isSwitchOn: true, developerModelPath: "/tmp/a.gguf", isModelFilePresent: true, isPlatformSupported: true, isCameraBusyWithScreenRecording: true)) == .skip(.cameraInUseByScreenRecording), "cameraBusy")
        check(LipReadingPolicy.shouldCapture(.init(isSwitchOn: true, developerModelPath: nil, isModelFilePresent: true, isPlatformSupported: true)) == .skip(.noDeveloperModelPath), "noDevPath")
        check(LipReadingPolicy.shouldCapture(.init(isSwitchOn: true, developerModelPath: "https://x/a.gguf", isModelFilePresent: true, isPlatformSupported: true)) == .skip(.invalidDeveloperModelPath), "invalidDevPath")
        check(LipReadingPolicy.shouldCapture(.init(isSwitchOn: true, developerModelPath: "/tmp/a.gguf", isModelFilePresent: false, isPlatformSupported: true)) == .skip(.modelUnavailable), "modelUnavailable")

        if let p = LipReadingPolicy.LocalModelPath("/Users/dev/local/flare-lips-q8.gguf") {
            check(LipReadingPolicy.shouldRead(config: ready, acoustics: .loudRoom, isReaderReady: true, hasValidCrops: true, isLanguageSupported: true, todayText: "the bat sat") == .read(modelPath: p, lipWeight: 0.7, wordBonus: 2.1, deadline: .milliseconds(1_000)), "loudRoom reads")
            check(LipReadingPolicy.shouldRead(config: ready, acoustics: .whisper, isReaderReady: true, hasValidCrops: true, isLanguageSupported: true, todayText: "the bat sat") == .read(modelPath: p, lipWeight: 0.7, wordBonus: 2.1, deadline: .milliseconds(1_000)), "whisper reads")
        } else {
            check(false, "LocalModelPath returned nil")
        }
        check(LipReadingPolicy.shouldRead(config: ready, acoustics: .quiet, isReaderReady: true, hasValidCrops: true, isLanguageSupported: true, todayText: "the bat sat") == .keepToday(.quietRoom), "quiet keeps today")
        check(LipReadingPolicy.shouldRead(config: ready, acoustics: .unknown, isReaderReady: true, hasValidCrops: true, isLanguageSupported: true, todayText: "the bat sat") == .keepToday(.acousticsUnknown), "unknown keeps today")
        check(LipReadingPolicy.shouldRead(config: ready, acoustics: .loudRoom, isReaderReady: false, hasValidCrops: true, isLanguageSupported: true, todayText: "the bat sat") == .keepToday(.readerNotReady), "unready keeps today")
        check(LipReadingPolicy.shouldRead(config: ready, acoustics: .whisper, isReaderReady: true, hasValidCrops: false, isLanguageSupported: true, todayText: "the bat sat") == .keepToday(.noValidCrops), "noCrops keeps today")
        check(LipReadingPolicy.shouldRead(config: ready, acoustics: .loudRoom, isReaderReady: true, hasValidCrops: true, isLanguageSupported: false, todayText: "the bat sat") == .keepToday(.languageUnsupported), "langUnsupported keeps today")
        check(LipReadingPolicy.shouldRead(config: ready, acoustics: .loudRoom, isReaderReady: true, hasValidCrops: true, isLanguageSupported: true, todayText: "привет мир") == .keepToday(.languageUnsupported), "cyrillic keeps today")
        check(LipReadingPolicy.shouldRead(config: .init(isSwitchOn: true, developerModelPath: "/tmp/a.gguf", isModelFilePresent: true, isPlatformSupported: true, deadline: .zero), acoustics: .loudRoom, isReaderReady: true, hasValidCrops: true, isLanguageSupported: true, todayText: "the bat sat") == .keepToday(.timedOut), "zero deadline keeps today")
        check(LipReadingPolicy.isEnglishSupported(todayText: "the bat sat", keyboardLanguage: "en-US"), "english supported")
        check(!LipReadingPolicy.isEnglishSupported(todayText: "the bat sat", keyboardLanguage: "ru-RU"), "russian keyboard unsupported")
        check(!LipReadingPolicy.isEnglishSupported(todayText: "привет мир", keyboardLanguage: "en-US"), "cyrillic unsupported")

        let readDec = LipReadingPolicy.shouldRead(config: ready, acoustics: .loudRoom, isReaderReady: true, hasValidCrops: true, isLanguageSupported: true, todayText: "bat")
        check(LipReadingPolicy.resolve(todayText: "bat", decision: readDec, outcome: .joined(text: "cat", lipsBest: "cat")) == .init(text: "cat", source: .joined, skipReason: nil), "joined wins")
        check(LipReadingPolicy.resolve(todayText: "bat", decision: readDec, outcome: .timedOut) == .init(text: "bat", source: .today, skipReason: .timedOut), "timeout -> today")
        check(LipReadingPolicy.resolve(todayText: "bat", decision: readDec, outcome: .cancelled) == .init(text: "bat", source: .today, skipReason: .cancelled), "cancel -> today")
        check(LipReadingPolicy.resolve(todayText: "bat", decision: readDec, outcome: .failed) == .init(text: "bat", source: .today, skipReason: .readerFailed), "failed -> today")
        check(LipReadingPolicy.resolve(todayText: "bat", decision: readDec, outcome: .nonsense) == .init(text: "bat", source: .today, skipReason: .readerNonsense), "nonsense -> today")
        check(LipReadingPolicy.resolve(todayText: "bat", decision: readDec, outcome: .joined(text: "<unk> \u{2581}cat", lipsBest: nil)) == .init(text: "bat", source: .today, skipReason: .readerNonsense), "plausibility -> today")
        check(LipReadingPolicy.resolve(todayText: "bat", decision: readDec, outcome: .emptyJoin) == .init(text: "bat", source: .today, skipReason: .joinEmpty), "emptyJoin -> today")
        check(LipReadingPolicy.resolve(todayText: "bat", decision: readDec, outcome: .joined(text: "  ", lipsBest: nil)) == .init(text: "bat", source: .today, skipReason: .joinEmpty), "whitespace join -> today")
        check(LipReadingPolicy.resolve(todayText: "bat", decision: readDec, outcome: nil) == .init(text: "bat", source: .today, skipReason: .readerFailed), "nil outcome -> today")
        check(LipReadingPolicy.resolve(todayText: "привет", decision: readDec, outcome: .joined(text: "cat", lipsBest: "cat")) == .init(text: "привет", source: .today, skipReason: .languageUnsupported), "cyrillic resolve -> today")
        check(LipReadingPolicy.resolve(todayText: "hello", decision: readDec, outcome: .joined(text: "hello there", lipsBest: "hello my good friend"), allowLipsAloneWhenEarSilent: false) == .init(text: "hello there", source: .joined, skipReason: nil), "lipsAlone off")
        check(LipReadingPolicy.resolve(todayText: "hello", decision: readDec, outcome: .joined(text: "hello there", lipsBest: "hello my good friend"), allowLipsAloneWhenEarSilent: true) == .init(text: "hello my good friend", source: .lipsAlone, skipReason: nil), "lipsAlone on")
        let quietDec = LipReadingPolicy.shouldRead(config: ready, acoustics: .quiet, isReaderReady: true, hasValidCrops: true, isLanguageSupported: true, todayText: "today")
        check(LipReadingPolicy.resolve(todayText: "today", decision: quietDec, outcome: .joined(text: "changed", lipsBest: "changed")) == .init(text: "today", source: .today, skipReason: .quietRoom), "quiet overrides outcome")

        let f = [UInt8](repeating: 42, count: LipCropSequence.pixelsPerFrame)
        check(LipCropSequence(frameCount: 1, lip: f, face: f, faceSeen: [true], firstFrameTimestamp: 0).isValid, "valid crop")
        check(!LipCropSequence(frameCount: 1, lip: f, face: f, faceSeen: [false], firstFrameTimestamp: 0).isValid, "no face invalid")
        check(!LipCropSequence(frameCount: 1, lip: [], face: f, faceSeen: [true], firstFrameTimestamp: 0).isValid, "short crop invalid")
        check(LipCameraFrame(timestampSeconds: 1.0, width: 4, height: 2, bytesPerRow: 4, luma: Data(repeating: 0, count: 8)).isValid, "valid frame")
        check(!LipCameraFrame(timestampSeconds: .nan, width: 4, height: 2, bytesPerRow: 4, luma: Data(repeating: 0, count: 8)).isValid, "nan frame invalid")
        check(!LipCameraFrame(timestampSeconds: 1.0, width: 1, height: .max, bytesPerRow: 2, luma: Data()).isValid, "overflow frame invalid")

        if failures == 0 {
            print("OK: all 47 LipReadingPolicy & port checks passed")
        } else {
            print("FAILED: \(failures) policy checks")
            exit(1)
        }
    }
}
