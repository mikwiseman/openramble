// Just enough of AVFoundation to write one channel of sound and read it back, in a
// file that only this can read. For tests on Linux only.
import Foundation

public typealias AVAudioFramePosition = Int64
public typealias AVAudioFrameCount = UInt32
public typealias AVAudioChannelCount = UInt32

public struct AVAudioFormat: Sendable {
    public enum Common: Sendable { case pcmFormatFloat32 }
    public let sampleRate: Double
    public var settings: [String: Any] { ["rate": sampleRate] }

    public init?(commonFormat _: Common, sampleRate: Double, channels: AVAudioChannelCount, interleaved _: Bool) {
        guard channels == 1 else { return nil }
        self.sampleRate = sampleRate
    }
}

public final class AVAudioPCMBuffer {
    public let frameCapacity: AVAudioFrameCount
    public var frameLength: AVAudioFrameCount = 0
    public let floatChannelData: [UnsafeMutablePointer<Float>]?

    public init?(pcmFormat _: AVAudioFormat, frameCapacity: AVAudioFrameCount) {
        self.frameCapacity = frameCapacity
        floatChannelData = [.allocate(capacity: max(1, Int(frameCapacity)))]
    }

    deinit { floatChannelData?[0].deallocate() }
}

public final class AVAudioFile {
    private static let mark = Data("ONLINUX1".utf8)
    private let url: URL
    public let sampleRate: Double
    public private(set) var samples: [Float] = []
    public var length: AVAudioFramePosition { Int64(samples.count) }

    public init(forWriting url: URL, settings: [String: Any]) throws {
        self.url = url
        sampleRate = settings["rate"] as? Double ?? 0
        try save()
    }

    public init(forReading url: URL) throws {
        self.url = url
        let all = try Data(contentsOf: url)
        guard all.starts(with: Self.mark), all.count >= 16 else { throw CocoaError(.fileReadCorruptFile) }
        sampleRate = all.dropFirst(8).prefix(8).withUnsafeBytes { $0.loadUnaligned(as: Double.self) }
        samples = [Float](unsafeUninitializedCapacity: (all.count - 16) / 4) { to, count in
            count = all.dropFirst(16).copyBytes(to: to) / 4
        }
    }

    public func write(from buffer: AVAudioPCMBuffer) throws {
        samples += UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength))
        try save()
    }

    private func save() throws {
        let rate = withUnsafeBytes(of: sampleRate) { Data($0) }
        try (Self.mark + rate + samples.withUnsafeBytes { Data($0) }).write(to: url)
    }
}
