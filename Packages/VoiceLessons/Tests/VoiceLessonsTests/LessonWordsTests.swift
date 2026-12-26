import Testing
@testable import VoiceLessons

@Suite("What counts as a wrong word") struct LessonWordsTests {
    @Test("Marks, capitals, ё and um do not count")
    func spelling() {
        #expect(LessonWords.wrong("Um, okay. Ещё раз!", beside: "ok еще раз") == (0, 3))
        #expect(LessonWords.wrong("don’t stop", beside: "Don't stop") == (0, 2))
    }

    @Test("A number is one thing, however it is written")
    func numbers() {
        #expect(LessonWords.wrong("we need 1,250 of them", beside: "we need one thousand two hundred fifty of them") == (0, 5))
        #expect(LessonWords.wrong("в 9:30 двадцать пятого", beside: "в девять тридцать 25-го") == (0, 2))
        #expect(LessonWords.wrong("семья", beside: "семь") == (1, 1))
    }

    @Test("Another word, a missing one and one too many cost the same")
    func distance() {
        #expect(LessonWords.wrong("the cat sat", beside: "the bat sat") == (1, 3))
        #expect(LessonWords.wrong("the sat", beside: "the cat sat") == (1, 3))
        #expect(LessonWords.wrong("the fat cat sat", beside: "the cat sat") == (1, 3))
        #expect(LessonWords.wrong("", beside: "a cat") == (2, 2))
        #expect(LessonWords.wrong("a cat", beside: "") == (2, 0))
    }

    @Test("A teacher that goes in circles, says nothing or too much is not believed")
    func doubt() {
        #expect(LessonWords.doubt("", seconds: 5) == "empty")
        #expect(LessonWords.doubt("Thank you very much for coming.", seconds: 5) == nil)
        #expect(LessonWords.doubt("so so so so", seconds: 5) == "repeats itself")
        #expect(LessonWords.doubt("no yes no yes no yes no yes", seconds: 9) == "repeats itself")
        #expect(LessonWords.doubt("one two three four five six seven", seconds: 1) == "too fast")
    }

    @Test("The model's own letters")
    func letters() {
        #expect(LessonWords.inTheModelsLetters("Ещё «раз» — и всё… (почти); да") == "Ещё раз и всё. почти, да")
        #expect(LessonWords.inTheModelsLetters("It’s  “fine” ,  really ... yes?!") == "It's fine, really. yes?!")
        #expect(LessonWords.inTheModelsLetters("όλος well-known") == "όλοσ well-known")
        #expect(LessonWords.inTheModelsLetters("... и вот") == "и вот")
    }

    @Test("Ramble's ё stays where the teacher writes е")
    func dots() {
        #expect(LessonWords.lesson("Все хорошо, еще раз.", beside: "всё хорошо ещё раз") == "Всё хорошо, ещё раз.")
        // Each in its place, as long as both have the word as often.
        #expect(LessonWords.lesson("Все и все.", beside: "Все и всё.") == "Все и всё.")
        #expect(LessonWords.lesson("Все, все и все.", beside: "Все и всё.") == "Все, все и все.")
        // What Ramble didn't write is the teacher's word.
        #expect(LessonWords.lesson("Моем ее «пол».", beside: "Мой ем её.") == "Моем её пол.")
        #expect(LessonWords.lesson("Ещё", beside: "еще") == "Ещё")
        #expect(LessonWords.lesson("Well, it's fine", beside: "") == "Well, it's fine")
    }
}
