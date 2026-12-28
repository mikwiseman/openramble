import Foundation

// Just enough of AVFoundation for EmptyTakeTests: the samples as raw floats.
typealias AVAudioFramePosition = Int64
typealias AVAudioFrameCount = UInt32

struct AVAudioFormat {
    enum Common { case pcmFormatFloat32 }
}

let AVFormatIDKey = "format"
let AVSampleRateKey = "rate"
let AVNumberOfChannelsKey = "channels"
let AVLinearPCMBitDepthKey = "bits"
let AVLinearPCMIsFloatKey = "float"
let kAudioFormatLinearPCM = 1

final class AVAudioPCMBuffer {
    var frameLength: AVAudioFrameCount = 0
    let floatChannelData: [UnsafeMutablePointer<Float>]?

    init?(pcmFormat: AVAudioFormat, frameCapacity: AVAudioFrameCount) {
        floatChannelData = [.allocate(capacity: max(1, Int(frameCapacity)))]
    }

    deinit { floatChannelData?[0].deallocate() }
}

final class AVAudioFile {
    let url: URL
    let processingFormat = AVAudioFormat()

    init(forReading url: URL) throws {
        self.url = url
        _ = try Data(contentsOf: url)
    }

    init(forWriting url: URL, settings: [String: Any], commonFormat: AVAudioFormat.Common, interleaved: Bool) throws {
        self.url = url
        try Data().write(to: url)
    }

    var length: AVAudioFramePosition { Int64((try? Data(contentsOf: url).count) ?? 0) / 4 }

    func write(from buffer: AVAudioPCMBuffer) throws {
        try Data(bytes: buffer.floatChannelData![0], count: Int(buffer.frameLength) * 4).write(to: url)
    }
}
