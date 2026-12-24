import AVFoundation
import DictationCore
import Observation

/// The café around a voice, and a stranger in it who reads a fairy tale
/// without a pause. See `THIRD_PARTY_LICENSES.md` for who recorded them.
enum CafeSound {
    /// 13 seconds, 16 kHz mono, as the engine hears.
    static func recording(for language: AppLanguage, in bundle: Bundle = .app) -> [Float] {
        let name = language == .russian ? "cafe-ru" : "cafe-en"
        guard let url = bundle.url(forResource: name, withExtension: "m4a"),
              let file = try? AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false),
              let buffer = AVAudioPCMBuffer(
                  pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)
              ),
              (try? file.read(into: buffer)) != nil,
              let samples = buffer.floatChannelData?[0]
        else { return [] }
        return Array(UnsafeBufferPointer(start: samples, count: Int(buffer.frameLength)))
    }

    /// The bytes of a WAV file that is never written: 16 kHz mono.
    static func file(of samples: [Float]) -> Data {
        var data = Data(capacity: 44 + samples.count * 2)
        func add<Number: FixedWidthInteger>(_ value: Number) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        let bytes = UInt32(samples.count * 2)
        data.append(contentsOf: Array("RIFF".utf8))
        add(36 + bytes)
        data.append(contentsOf: Array("WAVEfmt ".utf8))
        add(UInt32(16))
        add(UInt16(1))
        add(UInt16(1))
        add(UInt32(16_000))
        add(UInt32(32_000))
        add(UInt16(2))
        add(UInt16(16))
        data.append(contentsOf: Array("data".utf8))
        add(bytes)
        for sample in samples { add(UInt16(bitPattern: Int16(max(-1, min(1, sample)) * 32_767))) }
        return data
    }
}

/// Plays what was mixed, from memory. Headphones can take seconds to wake, so
/// nothing of the sound output is asked on the main thread.
@MainActor
@Observable
final class CafePlayer {
    private(set) var isPlaying = false
    @ObservationIgnored private let output = Output()
    @ObservationIgnored private var playing: Task<Void, Never>?

    func toggle(_ samples: [Float]) {
        guard !isPlaying else { return stop() }
        isPlaying = true
        playing = Task { [output] in
            await output.play(samples)
            if !Task.isCancelled { isPlaying = false }
        }
    }

    func stop() {
        playing?.cancel()
        playing = nil
        isPlaying = false
    }

    private actor Output {
        /// Until the end, or until nobody wants to hear it.
        func play(_ samples: [Float]) async {
            guard !Task.isCancelled,
                  let player = try? AVAudioPlayer(data: CafeSound.file(of: samples)),
                  player.play()
            else { return }
            while player.isPlaying, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(50))
            }
            player.stop()
        }
    }
}
