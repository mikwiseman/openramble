// Does this Mac hand over its built-in microphones one by one?
//
//   swift three-mics.swift [seconds, 20 if left out] [file.wav, no file if left out]
//
// Speak from where you sit while it runs. It prints how many channels the
// built-in microphone has before and after voice processing is on, how loud
// each one is, and how far apart in time the sound reaches them. Without a
// file name nothing is written down.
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

let seconds = CommandLine.arguments.count > 1 ? Double(CommandLine.arguments[1]) ?? 20 : 20
guard await AVCaptureDevice.requestAccess(for: .audio) else { fatalError("This terminal may not use the microphone.") }
guard let device = builtInMicrophone(), let before = format(of: device) else { fatalError("No built-in microphone.") }
print("before: \(before.mChannelsPerFrame) channel(s) at \(Int(before.mSampleRate)) Hz")

let engine = AVAudioEngine()
try engine.inputNode.setVoiceProcessingEnabled(true)
engine.inputNode.voiceProcessingOtherAudioDuckingConfiguration = .init(enableAdvancedDucking: false, duckingLevel: .min)
engine.inputNode.installTap(onBus: 0, bufferSize: 4_800, format: nil) { _, _ in }
engine.prepare()
try engine.start()
try await Task.sleep(for: .seconds(1))

guard let now = format(of: device) else { fatalError("The microphone went away.") }
let channels = Int(now.mChannelsPerFrame)
print("with voice processing: \(channels) channel(s) at \(Int(now.mSampleRate)) Hz")
guard now.mFormatFlags & kAudioFormatFlagIsFloat != 0, now.mBitsPerChannel == 32 else { fatalError("Not 32-bit float.") }

let heard = Heard()
var proc: AudioDeviceIOProcID?
let made = AudioDeviceCreateIOProcIDWithBlock(&proc, device, nil) { _, input, _, _, _ in
    let buffer = input.pointee.mBuffers
    guard let data = buffer.mData else { return }
    let floats = data.assumingMemoryBound(to: Float.self)
    heard.add(UnsafeBufferPointer(start: floats, count: Int(buffer.mDataByteSize) / MemoryLayout<Float>.size))
}
guard made == noErr, let proc else { fatalError("Could not listen beside voice processing (\(made)).") }
AudioDeviceStart(device, proc)
print("Speak for \(Int(seconds)) seconds.")
try await Task.sleep(for: .seconds(seconds))
AudioDeviceStop(device, proc)
AudioDeviceDestroyIOProcID(device, proc)
engine.stop()

let samples = heard.all
let frames = samples.count / channels
guard frames > 0 else { fatalError("Nothing arrived.") }
let each = (0 ..< channels).map { channel in (0 ..< frames).map { samples[$0 * channels + channel] } }
for (index, sound) in each.enumerated() {
    let level = (sound.reduce(0.0) { $0 + Double($1 * $1) } / Double(frames)).squareRoot()
    print(String(format: "channel %d: %.1f dB", index + 1, 20 * log10(max(level, 1e-9))))
}
for a in 0 ..< channels {
    for b in a + 1 ..< channels {
        let far = gap(each[a], each[b])
        let verdict = far.alike > 0.9999 ? "the same sound" : "two microphones"
        print(String(format: "channels %d and %d: %.2f samples apart, %.4f alike, ", a + 1, b + 1, far.samples, far.alike) + verdict)
    }
}

if CommandLine.arguments.count > 2 {
    guard let layout = AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | UInt32(channels)) else {
        fatalError("No layout for \(channels) channels.")
    }
    let shape = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: now.mSampleRate, interleaved: false, channelLayout: layout)
    let file = try AVAudioFile(
        forWriting: URL(fileURLWithPath: CommandLine.arguments[2]), settings: shape.settings,
        commonFormat: .pcmFormatFloat32, interleaved: false
    )
    guard let buffer = AVAudioPCMBuffer(pcmFormat: shape, frameCapacity: AVAudioFrameCount(frames)),
          let out = buffer.floatChannelData else { fatalError("No room for the file.") }
    buffer.frameLength = AVAudioFrameCount(frames)
    for channel in 0 ..< channels {
        for frame in 0 ..< frames { out[channel][frame] = each[channel][frame] }
    }
    try file.write(from: buffer)
    print("written: \(CommandLine.arguments[2])")
}
