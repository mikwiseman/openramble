import DictationCore
import Foundation
import LocalASR
import VoiceLessons

/// "Read my lips" gets better at one mouth: Ramble learns it from what the person dictates with the
/// camera on (`EverydayLips`). There is no switch for it. The question before the lips says so, whoever turned
/// them on without it is asked once on their card, and "Delete" beside them ends it.
extension AppState {
    static let learnsFromDictationsKey = "lipsLearnFromDictations"
    /// No version does it yet: it waits until a real Mac has shown that it learns. Nobody is asked, and nothing
    /// is kept, also not for somebody who has said yes in a version that was only tried.
    static let learnsLipsFromDictations = false

    /// Nil until the person has read what is learned, and said yes or no to it.
    var lipsMayLearn: Bool? {
        get {
            access(keyPath: \.lipsMayLearn)
            return defaults.object(forKey: Self.learnsFromDictationsKey) as? Bool
        }
        set {
            withMutation(keyPath: \.lipsMayLearn) { defaults.set(newValue, forKey: Self.learnsFromDictationsKey) }
            syncEverydayLips()
        }
    }

    /// This Mac can teach them at all.
    var canTeachLips: Bool { canTeachLipsForTests ?? (lipHelper != nil) }

    private var lipHelper: URL? { lipHelperForTests ?? LipLessonProcess.program }

    /// It learns from dictations, and not only from lines that somebody reads.
    var canLearnLipsFromDictations: Bool { (learnsLipsFromDictationsForTests ?? Self.learnsLipsFromDictations) && canTeachLips }

    /// The lips are read already, and nobody has asked yet.
    var asksToLearnLips: Bool {
        lipsMayLearn == nil && canLearnLipsFromDictations && keepsDictations && knowsYourMouth && lipsAreReady
    }

    /// Whoever is there to learn from the next dictation, or nobody.
    @discardableResult
    func syncEverydayLips() -> EverydayLips? {
        guard lipsMayLearn == true, canLearnLipsFromDictations, keepsDictations, let program = lipHelper, let lips = personalLips,
              let reader = LipReadingPolicy.LocalModelPath(lipReadingConfiguration().developerModelPath) else {
            // Without the reader, or while a recording has the camera, nothing is thrown away.
            if lipsMayLearn != true || !keepsDictations {
                everydayLips?.leave()
                everydayLips = nil
            }
            return everydayLips
        }
        if let everydayLips, everydayLips.reader == reader.path { return everydayLips }
        let eyes = OreLipEyes(modelPath: reader)
        var surroundings = EverydayLips.Surroundings(
            look: { await eyes.look(at: $0, hearing: $1) }, rest: { eyes.rest() },
            said: { [weak self] id in self?.history.first { $0.id == id }?.text },
            night: { [weak self] in self?.nightForLips(beside: lips.root) ?? LessonNight() },
            start: { try LipLessonProcess(program: program, arguments: ["--lips"], job: $0, quality: .utility) },
            hasChanged: { [weak self] in self?.refreshLipLearningSummaryFromDiskIfNeeded() }
        )
        lipSurroundingsForTests?(&surroundings)
        everydayLips = EverydayLips(reader: reader.path, lips: lips, defaults: defaults, surroundings: surroundings)
        return everydayLips
    }

    /// Something in History was deleted. Its numbers go with it, also while the lips are away.
    func dictationsOfLipsChanged() {
        if let everydayLips {
            everydayLips.historyChanged(to: Set(history.map(\.id)))
        } else if lipsMayLearn == true, let root = personalLips?.root {
            LipLessonShelf(in: root).keep(only: Set(history.map(\.id)))
        }
    }

    /// "Delete" beside the switch: also the yes to learning goes, where nothing was learned yet.
    var canForgetLips: Bool { (learnsYourLipsSummary.hasAnyStoredSums || lipsMayLearn == true) && !showsLearnMyLipsSetting }

    func nightForLips(beside folder: URL) -> LessonNight {
        var night = LessonCenter.Surroundings.nightNow(disk: folder.deletingLastPathComponent())
        night.isBusy = isInUse || lessons?.lesson != nil
        // Switched off, the lips keep what they know, and nothing new is learned.
        let sinceDictation = lastDictationDate.map { max(0, Date().timeIntervalSince($0)) } ?? .infinity
        night.sinceDictation = isOn(.lips) ? sinceDictation : 0
        return night
    }
}
