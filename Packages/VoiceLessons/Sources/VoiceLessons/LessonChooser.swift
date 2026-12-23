import Foundation

/// Which dictations teach, and which are kept apart to test what was learned.
public enum LessonChooser {
    /// One stretch of three hours in this many only tests.
    static let oneIn: UInt64 = 5
    static let stretch: Double = 3 * 3600
    /// Less than a second holds no sentence. A long dictation is fine: the helper
    /// cuts it at pauses, see `LessonCutter`.
    static let shortest = 1.0

    /// Whether a dictation only tests. It follows from the clock alone, by
    /// stretches of three hours: what was said together stays together, and a
    /// dictation never moves from one side to the other, also when others
    /// before it are deleted. So no version is ever tested on what taught it.
    public static func onlyTests(_ date: Date) -> Bool {
        var x = UInt64(bitPattern: Int64((date.timeIntervalSince1970 / stretch).rounded(.down)))
        x &+= 0x9E37_79B9_7F4A_7C15
        x = (x ^ (x >> 30)) &* 0xBF58_476D_1CE4_E5B9
        x = (x ^ (x >> 27)) &* 0x94D0_49BB_1331_11EB
        return (x ^ (x >> 31)) % oneIn == 0
    }

    /// The newest dictations first, up to so many minutes on each side.
    public static func choose(
        _ takes: [LessonTake], lessonMinutes: Double, testMinutes: Double
    ) -> (lessons: [LessonTake], tests: [LessonTake]) {
        var lessons: [LessonTake] = [], tests: [LessonTake] = []
        var taught = 0.0, tested = 0.0
        for take in takes.sorted(by: { ($0.date, $0.id) > ($1.date, $1.id) })
            where take.seconds >= shortest {
            if onlyTests(take.date) {
                if tested < testMinutes * 60 {
                    tests.append(take)
                    tested += take.seconds
                }
            } else if taught < lessonMinutes * 60 {
                lessons.append(take)
                taught += take.seconds
            }
        }
        return (lessons, tests)
    }

    /// Minutes of these dictations.
    public static func minutes(_ takes: [LessonTake]) -> Double {
        takes.reduce(0) { $0 + $1.seconds } / 60
    }
}
