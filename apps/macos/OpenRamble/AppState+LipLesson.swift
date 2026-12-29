import DictationCore
import Foundation
import LocalASR
import VoiceLessons

/// "Let Ramble learn my lips": what a lesson of the lips needs of the app (`LipLesson`).
///
/// Nobody is offered one yet (docs/lip-lessons.md says what is missing). Only a key in the
/// settings on the disk shows the button: `defaults write is.waiwai.dictation teachesLips -bool true`.
extension AppState {
    static let teachesLipsKey = "teachesLips"
    /// How many lessons were kept, so that the next one has other lines.
    static let lipLessonsKey = "lipLessons"

    var mayTeachLips: Bool {
        defaults.bool(forKey: Self.teachesLipsKey) && mayTryLips && LipLessonProcess.program != nil
    }

    /// What was learned, which "Forget" takes away.
    var personalLips: PersonalLips? { (try? paths.models()).map(PersonalLips.init(inModels:)) }

    /// A new lesson, or the one that went on without the page and what became of it.
    func beginLipLesson() {
        guard lipLesson == nil, mayTeachLips, let program = LipLessonProcess.program, let lips = personalLips,
              let reader = LipReadingPolicy.LocalModelPath(lipReadingConfiguration().developerModelPath) else { return }
        let eyes = OreLipEyes(modelPath: reader)
        lipLesson = try? LipLesson(
            turn: defaults.integer(forKey: Self.lipLessonsKey), reader: reader.path, lips: lips,
            surroundings: .init(
                look: { await eyes.look(at: $0) }, rest: { eyes.rest() },
                start: { try LipLessonProcess(program: program, arguments: ["--lips"], job: $0, quality: .userInitiated) },
                isOver: { [weak self] in self?.noteLipLesson($0) }
            )
        )
    }

    /// The last one brought nothing.
    func beginLipLessonAgain() {
        lipLesson = nil
        beginLipLesson()
    }

    private func noteLipLesson(_ end: LipLesson.End) {
        if end == .better { defaults.set(defaults.integer(forKey: Self.lipLessonsKey) + 1, forKey: Self.lipLessonsKey) }
        refreshLipLearningSummaryFromDiskIfNeeded()
    }

    /// The page is left. What only learns goes on without it.
    func leaveLipLesson() {
        guard let lesson = lipLesson else { return }
        if case .learning = lesson.stage { return }
        lesson.leave()
        lipLesson = nil
    }

    /// The camera of a dictation, whose film the lesson sees once more.
    func lessonCamera(_ camera: any LipCameraCapturing) -> any LipCameraCapturing {
        let isLesson = lipLesson?.stage == .reading || isReadingForLips
        guard isLesson || syncEverydayLips() != nil && knowsYourMouth else { return camera }
        return LipLessonCamera(camera) { [weak self] session, film in
            Task { @MainActor [weak self] in
                guard isLesson else {
                    self?.everydayLips?.saw(film, in: session)
                    return
                }
                self?.lipLesson?.saw(film, in: session)
                self?.readingLesson?.saw(film, in: session)
            }
        }
    }
}
