import Foundation
import LessonNet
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

/// The lip reader in the app's own engine, as everybody has it or with a learned part on.
final class LipEar {
    /// A part of this reader. It has to go before the ear does, so it holds on to it.
    final class Part {
        fileprivate let it: OpaquePointer
        private let ear: LipEar

        init(_ file: URL, for ear: LipEar) throws {
            guard let it = ore_lips_learned_open(ear.model, file.path, nil) else { throw LessonError.broken("lips-part") }
            (self.it, self.ear) = (it, ear)
        }

        deinit {
            ore_lips_wear(ear.session, nil)
            ore_lips_learned_close(it)
        }
    }

    fileprivate let model, session: OpaquePointer
    /// Which reader it is. A part and the numbers of its eyes belong to one alone.
    let mark: UInt64
    let width: Int
    private let count: Int

    init(_ file: URL) throws {
        guard let model = ore_lips_model_open(file.path, nil) else { throw LessonError.broken("lips-reader") }
        guard let session = ore_lips_open(model, 0) else {
            ore_lips_model_close(model)
            throw LessonError.broken("lips-session")
        }
        (self.model, self.session) = (model, session)
        (mark, width, count) = (ore_lips_model_mark(model), Int(ore_lips_model_dim(model)), Int(ore_lips_model_vocab(model)))
    }

    deinit {
        ore_lips_close(session)
        ore_lips_model_close(model)
    }

    /// How unlikely it finds these pieces in a film, by the piece.
    /// - Parameters:
    ///   - film: what its eyes gave, picture after picture.
    ///   - part: what it wears for this, or nil for the reader that everybody has.
    func price(_ film: [Float], _ pieces: [Int], with part: Part?) throws -> Double {
        let told = ([LipPupil.start] + pieces).map(Int32.init), next = pieces + [LipPupil.end]
        var logs = [Float](repeating: 0, count: told.count * count)
        guard ore_lips_wear(session, part?.it) == ORE_OK,
              ore_lips_encode_rows(session, film, Int32(film.count / width), nil) == ORE_OK,
              ore_lips_next_many(session, Int32(told.count), (0..<Int32(told.count)).map { $0 - 1 }, told, &logs, nil) == ORE_OK
        else { throw LessonError.broken("lips-run") }
        return -next.enumerated().reduce(0) { $0 + Double(logs[$1.offset * count + $1.element]) } / Double(next.count)
    }
}
