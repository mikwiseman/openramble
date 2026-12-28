// What LocalASR's own files take from files that are left out on Linux, or from
// Dispatch and Foundation on a Mac.
import AVFoundation
import Dispatch
import Foundation

public struct AudioFileReader: Sendable {
    public static let targetSampleRate: Double = 16_000
    public init() {}

    public enum Failure: Error, Sendable, Equatable {
        case unreadable(String)
        case emptyFile
        case durationExceeded(actual: TimeInterval, maximum: TimeInterval)
        case conversionFailed(String)
    }

    public func samples(from url: URL, maximumDuration: TimeInterval? = nil) throws -> [Float] {
        try Task.checkCancellation()
        return try Self.read(url, maximumDuration).samples
    }

    public func samplesOnDiskQueue(from url: URL, maximumDuration: TimeInterval? = nil) async throws -> [Float] {
        try samples(from: url, maximumDuration: maximumDuration)
    }

    static func read(_ url: URL, _ maximum: TimeInterval?) throws -> (samples: [Float], duration: TimeInterval) {
        let file: AVAudioFile
        do { file = try AVAudioFile(forReading: url) } catch { throw Failure.unreadable(error.localizedDescription) }
        guard file.length > 0 else { throw Failure.emptyFile }
        let duration = Double(file.length) / file.sampleRate
        if let maximum, duration > maximum { throw Failure.durationExceeded(actual: duration, maximum: maximum) }
        let step = file.sampleRate / targetSampleRate
        if step == 1 { return (file.samples, duration) }
        return ((0..<Int(Double(file.length) / step)).map { file.samples[Int(Double($0) * step)] }, duration)
    }
}

public actor AudioFileStream {
    public nonisolated let duration: TimeInterval
    private var rest: ArraySlice<Float>

    public init(url: URL, maximumDuration: TimeInterval? = nil) async throws {
        try Task.checkCancellation()
        let read = try AudioFileReader.read(url, maximumDuration)
        duration = read.duration
        rest = read.samples[...]
    }

    public func read(frames: Int = 16_384) async throws -> [Float] {
        try Task.checkCancellation()
        defer { rest = rest.dropFirst(frames) }
        return Array(rest.prefix(frames))
    }
}

/// A Mac says when memory gets short. Here nothing does.
final class DispatchSourceMemoryPressure: @unchecked Sendable {
    var data: DispatchSource.MemoryPressureEvent { [] }
    func setEventHandler(_: @escaping () -> Void) {}
    func activate() {}
    func resume() {}
    func cancel() {}
}

extension DispatchSource {
    struct MemoryPressureEvent: OptionSet, Sendable {
        let rawValue: Int
        static let normal = Self(rawValue: 1)
        static let warning = Self(rawValue: 2)
        static let critical = Self(rawValue: 4)
        static let all: Self = [.normal, .warning, .critical]
    }

    static func makeMemoryPressureSource(eventMask _: MemoryPressureEvent, queue _: DispatchQueue?) -> DispatchSourceMemoryPressure {
        DispatchSourceMemoryPressure()
    }
}

extension URLSessionConfiguration {
    var waitsForConnectivity: Bool { get { false } set {} }
    var allowsExpensiveNetworkAccess: Bool { get { true } set {} }
    var allowsConstrainedNetworkAccess: Bool { get { true } set {} }
}

extension ProcessInfo {
    enum ThermalState { case nominal, fair, serious, critical }
    var isLowPowerModeEnabled: Bool { false }
    var thermalState: ThermalState { .nominal }
}
