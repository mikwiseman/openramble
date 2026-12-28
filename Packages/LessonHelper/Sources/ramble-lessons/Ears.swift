import Foundation
import ORE
import VoiceLessons

/// A model that Ramble recognizes with, and the app's own engine: what it writes here is what the person would get.
final class Ear {
    private let model, session: OpaquePointer

    init(_ file: URL) throws {
        guard let model = ore_model_open(file.path, nil) else { throw LessonError.broken("engine-model") }
        guard let session = ore_session_open(model, 0) else {
            ore_model_close(model)
            throw LessonError.broken("engine-session")
        }
        (self.model, self.session) = (model, session)
    }

    deinit {
        ore_session_close(session)
        ore_model_close(model)
    }

    /// - Parameter lock: whom Voice Lock listens to, and how much each moment sounds like them; nil with the lock off.
    func write(_ sound: [Float], lock: (voice: [Float], curve: [Float])? = nil) throws -> String {
        let steps = Int32((lock?.curve.count ?? 0) / 4)
        guard ore_session_set_speaker_cond(session, lock?.voice, lock?.curve, steps) == 0,
              ore_run(session, sound, Int32(sound.count)) == ORE_OK
        else { throw LessonError.broken("engine-run") }
        return ore_text(session).map { String(cString: $0) } ?? ""
    }

    /// The parts of a dictation that a lesson takes whole: all of it, or pieces between pauses.
    func pieces(of sound: [Float]) throws -> [[Float]] {
        let step = Int(ore_model_vad_frame_samples(model))
        guard step > 0 else { throw LessonError.broken("engine-pauses") }
        var speech = [Float](repeating: 0, count: sound.count / step + 16), count: Int32 = 0
        guard ore_session_vad_probs(session, sound, Int32(sound.count), &speech, Int32(speech.count), &count) == ORE_OK
        else { throw LessonError.broken("engine-pauses") }
        speech.removeLast(speech.count - min(speech.count, Int(count)))
        return LessonCutter.pieces(speech: speech, frameSeconds: Double(step) / 16000, quiet: ore_model_vad_threshold(model)).map {
            Array(sound[min(sound.count, $0.lowerBound * step)..<($0.upperBound == speech.count ? sound.count : min(sound.count, $0.upperBound * step))])
        }
    }
}

/// The small model that tells voices apart.
final class VoiceEar {
    private let it: OpaquePointer

    init(_ file: URL) throws {
        guard let it = ore_speaker_open(file.path, 0, nil) else { throw LessonError.broken("voices-model") }
        self.it = it
    }

    deinit { ore_speaker_close(it) }

    /// 256 numbers that tell this voice from others. Nil if there is none, or not enough of it.
    func voice(in sound: [Float]) -> [Float]? {
        var out = [Float](repeating: 0, count: Int(ORE_SPEAKER_DIM))
        let count = min(sound.count, Int(ORE_SPEAKER_MAX_SAMPLES))
        return ore_speaker_embed(it, sound, Int32(count), 0, &out) == ORE_OK ? out : nil
    }

    /// How much a dictation sounds like this voice, as a whole and at each moment.
    func look(at sound: [Float], for voice: [Float]) -> LessonVoice.Look? {
        var alike: Float = 0, steps: Int32 = 0
        guard ore_speaker_scan(it, sound, Int32(min(sound.count, Int(ORE_SPEAKER_MAX_SAMPLES))), voice, 0, 0, &alike, nil, 0, nil) == ORE_OK
        else { return nil }
        var curve = [Float](repeating: 0, count: 4 * (sound.count / Int(ORE_SPEAKER_STEP_SAMPLES) + 16))
        guard ore_speaker_build_fddt(it, sound, Int32(sound.count), voice, &curve, Int32(curve.count / 4), &steps) == ORE_OK else { return nil }
        return LessonVoice.Look(alike: Double(alike), curve: Array(curve.prefix(4 * Int(steps))))
    }
}
