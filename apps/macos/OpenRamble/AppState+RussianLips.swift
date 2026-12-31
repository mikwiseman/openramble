import DictationCore
import Foundation
import LocalASR
import os

/// One person's own trial of Russian lips beside the voice (`RussianLips`).
///
/// It is switched on by nothing in the app and offered to nobody. Whoever tries it lays the file by
/// hand below Ramble's models, and without that file nothing here runs. It is looked for anew in every
/// dictation, because the page of the trial puts it there and takes it away between two of them.
extension AppState {
    static let russianLipsFile = "LipReader/russian-trial/lips-ru.gguf"

    func russianLips() -> RussianLipsSource? {
        guard let path = paths.installedModel(at: Self.russianLipsFile) else {
            russianLipsReader?.rest()
            russianLipsReader = nil
            return nil
        }
        let reader = russianLipsReader ?? OreRussianLips(file: URL(fileURLWithPath: path))
        russianLipsReader = reader
        reader.prepare()
        return RussianLipsSource(reader: reader) { took, answer in
            let ms = Int(took / .milliseconds(1))
            engineLog.notice("lips russian ms=\(ms) result=\(answer?.isSaid == true ? "a-sentence" : "nothing", privacy: .public)")
        }
    }
}
