import Testing
@testable import VoiceLessons

@Suite("When a lesson may start")
struct LessonNightTests {
    /// A Mac at night with everything a lesson needs.
    private func night(_ change: (inout LessonNight) -> Void = { _ in }) -> LessonNight {
        var night = LessonNight()
        night.isOnCharger = true
        night.sinceDictation = 3600
        night.sinceTouch = 3600
        night.freeBytes = 50_000_000_000
        night.hasTeacher = true
        night.minutes = 30
        night.newMinutes = 30
        change(&night)
        return night
    }

    @Test("A quiet, charging Mac with enough dictations learns")
    func starts() {
        #expect(night().wait() == nil)
        #expect(night { $0.sinceDictation = 600; $0.sinceTouch = 600 }.wait() == nil)
        #expect(night { $0.freeBytes = nil }.wait() == nil)
    }

    @Test("Nothing starts beside a person who is there")
    func leavesThePersonAlone() {
        #expect(night { $0.sinceDictation = 599 }.wait() == .time)
        #expect(night { $0.sinceTouch = 599 }.wait() == .time)
        #expect(night { $0.isBusy = true }.wait() == .time)
        #expect(night { $0.isWatched = true }.wait() == .time)
        #expect(night { $0.isHot = true }.wait() == .time)
    }

    @Test("There is one lesson a night")
    func oneANight() {
        #expect(night { $0.sinceLesson = 19 * 3600 }.wait() == .time)
        #expect(night { $0.sinceLesson = 20 * 3600 }.wait() == nil)
    }

    @Test("The first lesson takes 20 minutes, every other one 10 new ones")
    func amount() {
        #expect(night { $0.minutes = 12; $0.newMinutes = 12 }.wait() == .minutes(have: 12, need: 20))
        #expect(night { $0.minutes = 20; $0.newMinutes = 20 }.wait() == nil)
        #expect(night { $0.newMinutes = 4; $0.sinceLesson = 90_000 }.wait() == .minutes(have: 4, need: 10))
        #expect(night { $0.newMinutes = 10; $0.sinceLesson = 90_000 }.wait() == nil)
        // History was emptied since: there is too little to teach with.
        #expect(night { $0.minutes = 11; $0.newMinutes = 11; $0.sinceLesson = 90_000 }.wait()
            == .minutes(have: 11, need: 20))
    }

    @Test("A lesson that found too little comes back when that much was added")
    func whatWasMissing() {
        #expect(night { $0.newMinutes = 12; $0.sinceLesson = 90_000; $0.missing = 15 }.wait()
            == .minutes(have: 12, need: 15))
        #expect(night { $0.newMinutes = 12; $0.sinceLesson = 90_000; $0.missing = 3 }.wait() == nil)
    }

    @Test("A click skips the night, never the teacher, the amount, the disk or the charger")
    func asked() {
        let day = night {
            $0.sinceDictation = 1
            $0.sinceTouch = 0
            $0.isBusy = true
            $0.isWatched = true
            $0.isHot = true
            $0.sinceLesson = 60
        }
        #expect(day.wait() == .time)
        #expect(day.wait(asked: true) == nil)
        #expect(night { $0.hasTeacher = false }.wait(asked: true) == .teacher)
        #expect(night { $0.minutes = 5 }.wait(asked: true) == .minutes(have: 5, need: 20))
        #expect(night { $0.sinceLesson = 60; $0.newMinutes = 2 }.wait(asked: true) == .minutes(have: 2, need: 10))
        #expect(night { $0.freeBytes = 4_999_999_999 }.wait(asked: true) == .space)
        #expect(night { $0.isOnCharger = false }.wait(asked: true) == .charger)
        #expect(night { $0.isLowPower = true }.wait(asked: true) == .lowPower)
    }

    @Test("The Mac is kept awake only for a lesson that waits for quiet and nothing else")
    func near() {
        #expect(night { $0.sinceTouch = 20; $0.sinceDictation = 20 }.isNear)
        #expect(night { $0.isHot = true; $0.isWatched = true }.isNear)
        #expect(!night { $0.sinceLesson = 3600 }.isNear)
        #expect(!night { $0.isOnCharger = false }.isNear)
        #expect(!night { $0.minutes = 3 }.isNear)
        #expect(!night { $0.freeBytes = 0 }.isNear)
    }

    @Test("A running lesson stands still for the person and ends without the charger")
    func duty() {
        #expect(night().duty == .work)
        // Somebody at the Mac is no reason to stop what they or the night began.
        #expect(night { $0.sinceTouch = 0; $0.isWatched = true }.duty == .work)
        #expect(night { $0.isBusy = true }.duty == .rest)
        #expect(night { $0.isHot = true }.duty == .rest)
        #expect(night { $0.isOnCharger = false; $0.isBusy = true }.duty == .end)
        #expect(night { $0.isLowPower = true }.duty == .end)
    }
}
