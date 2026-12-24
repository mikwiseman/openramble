// Does this Mac hand over its built-in microphones one by one?
//
//   swiftc -O three-mics.swift -o three-mics
//   ./three-mics [seconds for each half, 10 if left out] [folder, nothing is kept if left out]
//
// Speak from where you sit while it runs, with a short pause now and then.
// It listens twice: as Ramble hears today, then with voice processing on. It
// prints how many channels the built-in microphone has each time, how loud
// each one is while somebody speaks and in the pauses, and how far apart in
// time the sound reaches them. With a folder it keeps today.wav and three.wav
// there, on this Mac only.
//
// Channels that are copies of each other say "the same sound". Separate
// microphones one inch in a row differ by up to 3.6 samples at 48 kHz.
import AVFoundation
import CoreAudio

func address(_ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
}

func builtInMicrophone() -> AudioDeviceID? {
    var list = address(kAudioHardwarePropertyDevices, kAudioObjectPropertyScopeGlobal)
    let system = AudioObjectID(kAudioObjectSystemObject)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(system, &list, 0, nil, &size) == noErr else { return nil }
    var devices = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
    guard AudioObjectGetPropertyData(system, &list, 0, nil, &size, &devices) == noErr else { return nil }
    return devices.first { device in
        var transport: UInt32 = 0
        var length = UInt32(MemoryLayout<UInt32>.size)
        var kind = address(kAudioDevicePropertyTransportType, kAudioObjectPropertyScopeGlobal)
        guard AudioObjectGetPropertyData(device, &kind, 0, nil, &length, &transport) == noErr else { return false }
        return transport == kAudioDeviceTransportTypeBuiltIn && format(of: device) != nil
    }
}

func format(of device: AudioDeviceID) -> AudioStreamBasicDescription? {
    var description = AudioStreamBasicDescription()
    var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
    var stream = address(kAudioDevicePropertyStreamFormat, kAudioDevicePropertyScopeInput)
    guard AudioObjectGetPropertyData(device, &stream, 0, nil, &size, &description) == noErr,
          description.mChannelsPerFrame > 0 else { return nil }
    return description
}

/// Everything the I/O proc hears, channels side by side as the device gives them.
final class Heard: @unchecked Sendable {
    private let lock = NSLock()
    private var samples: [Float] = []
    func add(_ buffer: UnsafeBufferPointer<Float>) { lock.withLock { samples.append(contentsOf: buffer) } }
    var all: [Float] { lock.withLock { samples } }
}

/// How many samples `b` is behind `a`, and how alike they are there (1: the same).
func gap(_ a: [Float], _ b: [Float], reach: Int = 12) -> (samples: Double, alike: Double) {
    let count = min(a.count, b.count)
    guard count > 4 * reach else { return (0, 0) }
    var energyA = 0.0, energyB = 0.0
    for i in reach ..< count - reach { energyA += Double(a[i] * a[i]); energyB += Double(b[i] * b[i]) }
    let scale = max((energyA * energyB).squareRoot(), 1e-12)
    let curve = (-reach ... reach).map { lag -> Double in
        var sum = 0.0
        for i in reach ..< count - reach { sum += Double(a[i] * b[i + lag]) }
        return sum / scale
    }
    let top = curve.indices.max { curve[$0] < curve[$1] } ?? reach
    guard top > 0, top < curve.count - 1 else { return (Double(top - reach), curve[top]) }
    let (left, middle, right) = (curve[top - 1], curve[top], curve[top + 1])
    let bend = left - 2 * middle + right
    return (Double(top - reach) + (bend == 0 ? 0 : 0.5 * (left - right) / bend), middle)
}

/// How loud the loud and the quiet moments are, in dB: 50 ms pieces, the 95th and the 10th of a hundred.
func loudness(_ sound: [Float], rate: Double) -> (speech: Double, pause: Double) {
    let size = max(Int(rate / 20), 1)
    let pieces = stride(from: 0, to: sound.count - size, by: size).map { start -> Double in
        var sum = 0.0
        for i in start ..< start + size { sum += Double(sound[i] * sound[i]) }
        return 10 * log10(max(sum / Double(size), 1e-14))
    }.sorted()
    guard !pieces.isEmpty else { return (-140, -140) }
    return (pieces[min(pieces.count * 95 / 100, pieces.count - 1)], pieces[pieces.count * 10 / 100])
}

/// Everything the device gives for a while, one array for each channel, through the same kind of I/O proc as Ramble's.
func listen(to device: AudioDeviceID, seconds: Double) async throws -> (channels: [[Float]], rate: Double, firstSound: Double) {
    guard let shape = format(of: device) else { fatalError("The microphone went away.") }
    guard shape.mFormatFlags & kAudioFormatFlagIsFloat != 0, shape.mBitsPerChannel == 32 else { fatalError("Not 32-bit float.") }
    let heard = Heard()
    var proc: AudioDeviceIOProcID?
    let made = AudioDeviceCreateIOProcIDWithBlock(&proc, device, nil) { _, input, _, _, _ in
        let buffer = input.pointee.mBuffers
        guard let data = buffer.mData else { return }
        let count = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size
        heard.add(UnsafeBufferPointer(start: data.assumingMemoryBound(to: Float.self), count: count))
    }
    guard made == noErr, let proc else { fatalError("Could not listen (\(made)).") }
    guard AudioDeviceStart(device, proc) == noErr else { fatalError("Could not start.") }
    try await Task.sleep(for: .seconds(seconds))
    AudioDeviceStop(device, proc)
    AudioDeviceDestroyIOProcID(device, proc)
    let channels = Int(shape.mChannelsPerFrame), samples = heard.all, frames = samples.count / channels
    guard frames > 0 else { fatalError("Nothing arrived.") }
    let each = (0 ..< channels).map { channel in (0 ..< frames).map { samples[$0 * channels + channel] } }
    let first = each[0].firstIndex { $0 != 0 } ?? frames
    return (each, shape.mSampleRate, Double(first) / shape.mSampleRate)
}

func report(_ name: String, _ sounds: [[Float]], rate: Double, firstSound: Double) {
    print("\(name): \(sounds.count) channel(s) at \(Int(rate)) Hz, " + String(format: "real sound after %.0f ms", firstSound * 1_000))
    for (index, sound) in sounds.enumerated() {
        let level = loudness(sound, rate: rate)
        print(String(format: "  channel %d: speech %.1f dB, pauses %.1f dB, %.1f dB between them",
                     index + 1, level.speech, level.pause, level.speech - level.pause))
    }
    for a in 0 ..< sounds.count {
        for b in a + 1 ..< sounds.count {
            let far = gap(sounds[a], sounds[b])
            let verdict = far.alike > 0.9999 ? "the same sound" : "two microphones"
            print(String(format: "  channels %d and %d: %.2f samples apart, %.4f alike, ", a + 1, b + 1, far.samples, far.alike) + verdict)
        }
    }
}

func keep(_ sounds: [[Float]], rate: Double, at url: URL) throws {
    guard let layout = AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | UInt32(sounds.count)) else {
        fatalError("No layout for \(sounds.count) channels.")
    }
    let shape = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, interleaved: false, channelLayout: layout)
    let file = try AVAudioFile(forWriting: url, settings: shape.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
    let frames = sounds[0].count
    guard let buffer = AVAudioPCMBuffer(pcmFormat: shape, frameCapacity: AVAudioFrameCount(frames)),
          let out = buffer.floatChannelData else { fatalError("No room for the file.") }
    buffer.frameLength = AVAudioFrameCount(frames)
    for (channel, sound) in sounds.enumerated() {
        for frame in 0 ..< frames { out[channel][frame] = sound[frame] }
    }
    try file.write(from: buffer)
    print("kept: \(url.path)")
}

let seconds = CommandLine.arguments.count > 1 ? Double(CommandLine.arguments[1]) ?? 10 : 10
let folder = CommandLine.arguments.count > 2 ? URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true) : nil
guard await AVCaptureDevice.requestAccess(for: .audio) else { fatalError("This program may not use the microphone.") }
guard let device = builtInMicrophone() else { fatalError("No built-in microphone.") }

print("Speak now, for \(Int(2 * seconds + 2)) seconds.")
let today = try await listen(to: device, seconds: seconds)

let engine = AVAudioEngine()
let asked = Date()
try engine.inputNode.setVoiceProcessingEnabled(true)
engine.inputNode.voiceProcessingOtherAudioDuckingConfiguration = .init(enableAdvancedDucking: false, duckingLevel: .min)
engine.inputNode.installTap(onBus: 0, bufferSize: 4_800, format: nil) { _, _ in }
engine.prepare()
try engine.start()
let took = Date().timeIntervalSince(asked)
try await Task.sleep(for: .seconds(1))
let three = try await listen(to: device, seconds: seconds)
engine.stop()

report("as Ramble hears today", today.channels, rate: today.rate, firstSound: today.firstSound)
report("with voice processing on", three.channels, rate: three.rate, firstSound: three.firstSound)
print(String(format: "switching voice processing on took %.0f ms", took * 1_000))
if let folder {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try keep(today.channels, rate: today.rate, at: folder.appendingPathComponent("today.wav"))
    try keep(three.channels, rate: three.rate, at: folder.appendingPathComponent("three.wav"))
}
