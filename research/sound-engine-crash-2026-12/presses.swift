// presses.swift MODE PRESSES switch|still LONGEST   opens and closes the microphone the way ThreeMicCaptureInput does,
// very shortly and very often, while the default microphone changes beside it. No sound is kept.
//   off    as the app does it: stop, then voice processing is switched off on the engine that is thrown away
//   keep   the engine is stopped and let go, its voice processing is never switched off
//   lane   as keep, and opening and closing never happen at the same time
import AVFoundation
import CoreAudio
import Foundation

setvbuf(stdout, nil, _IOLBF, 0)
let args = CommandLine.arguments
let mode = args[1], presses = Int(args[2])!, switches = args[3] == "switch", longest = Double(args[4])!

func address(_ s: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: s, mScope: scope, mElement: kAudioObjectPropertyElementMain)
}
func devices() -> [AudioDeviceID] {
    var a = address(kAudioHardwarePropertyDevices), n = UInt32(0)
    AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &n)
    var ids = [AudioDeviceID](repeating: 0, count: Int(n) / MemoryLayout<AudioDeviceID>.size)
    AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &n, &ids)
    return ids
}
func name(_ d: AudioDeviceID) -> String {
    var a = address(kAudioObjectPropertyName), s: CFString = "" as CFString, n = UInt32(MemoryLayout<CFString>.size)
    _ = withUnsafeMutablePointer(to: &s) { AudioObjectGetPropertyData(d, &a, 0, nil, &n, $0) }
    return s as String
}
func hears(_ d: AudioDeviceID) -> Bool {
    var a = address(kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput), n = UInt32(0)
    return AudioObjectGetPropertyDataSize(d, &a, 0, nil, &n) == noErr && n > 0
}
func setDefault(_ d: AudioDeviceID, _ which: AudioObjectPropertySelector) {
    var a = address(which), d = d
    AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, UInt32(MemoryLayout<AudioDeviceID>.size), &d)
}
let microphones = devices().filter(hears)
print("mode \(mode), \(presses) presses, macOS \(ProcessInfo.processInfo.operatingSystemVersionString), permission \(AVCaptureDevice.authorizationStatus(for: .audio).rawValue), microphones \(microphones.map(name))")

nonisolated(unsafe) var over = false
if switches {
    Thread {
        var k = 0
        while !over { k += 1; setDefault(microphones[k % microphones.count], kAudioHardwarePropertyDefaultInputDevice); Thread.sleep(forTimeInterval: Double.random(in: 0.02...0.4)) }
    }.start()
}

let oneAtATime = NSLock()
func close(_ engine: AVAudioEngine) {
    if mode == "lane" { oneAtATime.lock() }; defer { if mode == "lane" { oneAtATime.unlock() } }
    engine.inputNode.removeTap(onBus: 0)
    engine.stop()
    if mode == "off" { try? engine.inputNode.setVoiceProcessingEnabled(false) }
}
nonisolated(unsafe) var opened = 0, failed: [String: Int] = [:]
let count = NSLock()
func open() -> AVAudioEngine? {
    if mode == "lane" { oneAtATime.lock() }; defer { if mode == "lane" { oneAtATime.unlock() } }
    let engine = AVAudioEngine(), input = engine.inputNode
    do {
        try input.setVoiceProcessingEnabled(true)
        input.voiceProcessingOtherAudioDuckingConfiguration = .init(enableAdvancedDucking: false, duckingLevel: .min)
        input.installTap(onBus: 0, bufferSize: 1_024, format: nil) { _, _ in }
        engine.prepare()
        input.isVoiceProcessingBypassed = true
        try engine.start()
        count.withLock { opened += 1 }
        return engine
    } catch {
        count.withLock { failed["\((error as NSError).code)", default: 0] += 1 }
        engine.inputNode.removeTap(onBus: 0); engine.stop()
        if mode == "off" { try? engine.inputNode.setVoiceProcessingEnabled(false) }
        return nil
    }
}

// As in the app: two starts may run beside each other, closing has a lane of its own.
let starts = DispatchQueue(label: "start", attributes: .concurrent), closes = DispatchQueue(label: "teardown"), slots = DispatchSemaphore(value: 2), all = DispatchGroup()
for i in 0..<presses {
    slots.wait(); all.enter()
    starts.async {
        autoreleasepool {
            let engine = open()
            Thread.sleep(forTimeInterval: Double.random(in: 0...longest))
            closes.async { autoreleasepool { if let engine { close(engine) } }; slots.signal(); all.leave() }
        }
    }
    Thread.sleep(forTimeInterval: Double.random(in: 0.05...max(0.06, longest)))
    if i % 50 == 49 { print("\(i + 1) presses, \(opened) opened, failed \(failed)") }
}
all.wait(); over = true
print("alive at the end: \(opened) of \(presses) opened, failed \(failed)")
