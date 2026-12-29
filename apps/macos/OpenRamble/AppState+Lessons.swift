import DictationCore
import Foundation
import LocalASR
import VoiceLessons

/// "Learn from my dictations": what the lessons ask of the app. When Ramble learns and
/// what comes of it is decided by `LessonCenter`.
extension AppState: LessonHost {
    var learnsVoice: Bool { voiceLessonsAllowed && usesPersonalModel }

    /// With "Never" what was said stays until Ramble quits, and teaches nothing.
    var keepsDictations: Bool { historyRetention != .never }

    var needsTheMac: Bool { isInUse || everydayLips?.isLearning == true }

    /// By the person, and not by a lesson that nobody waits for.
    var isInUse: Bool {
        isRecognitionInProgress || isPlayingBack || importActivity.transcribing != nil
            || diarizingRecordingID != nil || isTeachingVoiceLock || isTeachingLips
    }

    /// The person sits in front of this one, so that of the voice stands still.
    private var isTeachingLips: Bool {
        switch lipLesson?.stage {
        case .reading, .learning: true
        case .over, nil: false
        }
    }

    private var isTeachingVoiceLock: Bool {
        if case .listening = voiceLockTeachingState { true } else { false }
    }

    var lastDictationDate: Date? { history.first.map { max($0.date, $0.continuedAt ?? $0.date) } }

    /// History writes an entry only after its sound is whole, so none of these
    /// is still being written.
    func lessonTakes() async -> [LessonTake] {
        guard keepsDictations, let historyStore else { return [] }
        let entries = history
        return await Task.detached(priority: .utility) {
            LessonTakes.from(entries, sound: historyStore.audioURL(for:)) {
                DictationHistoryStore.wavDurationSeconds(at: $0) ?? SoundPacking.seconds(of: $0)
            }
        }.value
    }

    var lessonModel: LessonModel? {
        guard let shippedModel, let voices = diarizationModelDirectory else { return nil }
        let taught = voiceLockProfiles.values.filter { $0.isReady && $0.embedding.count == 256 }
        return LessonModel(
            file: shippedModel.file,
            sum: shippedModel.sum,
            voices: voices.appending(path: "wespeaker_v2.mlmodelc/weights/weight.bin", directoryHint: .notDirectory),
            voice: taught.max { $0.updatedAt < $1.updatedAt }?.embedding
        )
    }

    var voicesModel: LessonDownload.Part {
        LessonDownload.Part(state: diarizationModelState, bytes: diarizationModelBytes)
    }

    func getVoicesModel() {
        if !diarizationModelState.isReady { installDiarizationModel() }
    }

    func useWhatWasLearned() async { await refreshModelState() }

    var engineInUse: URL? { activeModel?.current }

    func noteLesson(_ event: DiagnosticEvent, milliseconds: Int?, errorCode: Int?) {
        diagnostics.record(event, milliseconds: milliseconds, errorCode: errorCode)
    }

    // MARK: - For Settings

    /// The switch. A click on it is also the wish for the download, whose size
    /// stands under it. A switch that was on before an update downloads nothing
    /// by itself.
    func learnVoice(_ isOn: Bool) {
        guard !isOn || lessons != nil else { return }
        usesPersonalModel = isOn
        voiceLessonsAllowed = isOn
        guard isOn, keepsDictations, let lessons, !lessons.download.isReady else { return }
        lessons.fetch()
    }

    /// Everything that was learned goes, and the download for it.
    func deleteWhatWasLearned() {
        guard !isRecognitionInProgress else {
            notify(DictationNotice(
                kind: .warning, message: L10n.tr("Dictation is in progress. Wait for it to finish.")
            ))
            return
        }
        usesPersonalModel = false
        Task {
            // The engine is back on the normal model before the files go.
            await refreshModelState()
            // A take or a model install can keep the old engine open across the await.
            guard !usesPersonalModel, !isRecognitionInProgress, !isInstalling else {
                notify(DictationNotice(kind: .warning, message: L10n.mac(
                    "Something changed after you asked Ramble to delete it, so nothing was deleted. Please delete it again."
                )))
                return
            }
            if let lessons {
                if !(await lessons.delete()) { tellOfDeletion(.deletePersonalModel) }
                return
            }

            // An older installation can leave learned versions on a Mac with no teacher.
            // Only the versions and their record belong to this button here.
            guard let models = try? paths.models() else {
                notify(DictationNotice(kind: .failure, message: L10n.tr("Couldn’t save the change."), reason: .storage))
                return
            }
            let removed = delete(
                files: [LessonCenter.recordFile(beside: models)],
                folders: [models.appending(path: "Personal", directoryHint: .isDirectory)],
                keys: [LessonCenter.recordKey], for: .deletePersonalModel
            )
            await refreshModelState()
            if !removed { tellOfDeletion(.deletePersonalModel) }
        }
    }

    func startLessons(in surroundings: LessonCenter.Surroundings, models: URL, downloader: any ModelDownloading) throws {
        let company = try ModelManifest.bundledLessonCompany()
        lessons = try LessonCenter(
            host: self,
            teacher: [ModelManifest.bundledLessonTeacher()] + (company.map { [$0] } ?? []),
            models: models,
            downloader: downloader,
            defaults: defaults,
            surroundings: surroundings
        )
    }
}
