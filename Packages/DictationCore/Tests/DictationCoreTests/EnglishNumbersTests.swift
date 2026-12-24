import XCTest
@testable import DictationCore

/// The same cases as `en_numbers.rs`. The conformance fixtures check the two
/// against each other through the whole pipeline.
final class EnglishNumbersTests: XCTestCase {
    private func assertWrites(_ cases: [(String, String)], file: StaticString = #filePath, line: UInt = #line) {
        for (said, written) in cases {
            XCTAssertEqual(EnglishNumbers.write(said), written, "said: \(said)", file: file, line: line)
            XCTAssertEqual(EnglishNumbers.write(written), written, "twice: \(said)", file: file, line: line)
        }
    }

    func testWritesANumberInDigits() {
        assertWrites([
            ("The museum has its hundred and fiftieth birthday.", "The museum has its 150th birthday."),
            ("About hundred and twenty people came.", "About 120 people came."),
            ("It takes ninety to a hundred and ten minutes.", "It takes 90 to 110 minutes."),
            ("The video is four minutes and thirty eight seconds long.", "The video is 4 minutes and 38 seconds long."),
            ("From minus ten to plus five degrees.", "From minus 10 to plus 5 degrees."),
            (
                "The rate is six and a quarter percent, then two and three quarters percent.",
                "The rate is 6.25%, then 2.75%."
            ),
            ("Put it in the calendar for nine slash fifteen.", "Put it in the calendar for 9/15."),
            ("It is from the second to the ninth of february.", "It is from the 2nd to the 9th of February."),
            ("My alarm is set for six oh five, but I sleep.", "My alarm is set for 6:05, but I sleep."),
            ("Call me on oh two oh, seven nine four six, oh nine five eight.", "Call me on 020 7946 0958."),
            ("Call me on oh seven nine one one one two three four five six.", "Call me on 07911 123456."),
            ("It pays ninety to a hundred and ten thousand dollars a year.", "It pays $90,000 to $110,000 a year."),
            ("I need twenty five chairs.", "I need 25 chairs."),
            ("I need twenty-five chairs.", "I need 25 chairs."),
            (
                "We had one hundred and forty people and three hundred the year before.",
                "We had 140 people and 300 the year before."
            ),
            ("The answer is forty two.", "The answer is 42."),
            ("Install it on Ubuntu twenty four zero four first.", "Install it on Ubuntu 24.04 first."),
            ("It is eight thousand, eight hundred and forty-eight meters high.", "It is 8,848 meters high."),
            ("Fourteen million, seven hundred three thousand, six hundred ninety-two.", "14,703,692."),
            ("Fifteen thousand users.", "15,000 users."),
            ("About fifteen hundred of them.", "About 1,500 of them."),
            ("We have three billion parameters and twelve layers.", "We have 3 billion parameters and 12 layers."),
            ("Seven hundred and eighty six thousand people.", "786,000 people."),
            ("It has two point five million.", "It has 2.5 million."),
            ("About two and a half million.", "About 2.5 million."),
            ("A twenty-five-year-old car.", "A 25-year-old car."),
            ("A ten-minute call.", "A 10-minute call."),
            ("It weighs a hundred and ten pounds.", "It weighs 110 pounds."),
            ("\"I'm twenty seven, and he's thirty.\"", "\"I'm 27, and he's 30.\""),
        ])
    }

    func testWritesMoneyPercentAndDecimals() {
        assertWrites([
            ("It costs four hundred and ninety nine dollars.", "It costs $499."),
            ("They raised two point five million dollars.", "They raised $2.5 million."),
            ("That's five dollars.", "That's $5."),
            ("It was four dollars and fifty cents.", "It was $4.50."),
            ("Forty two euros and nine more.", "42 euros and nine more."),
            ("Up by fifteen percent.", "Up by 15%."),
            ("Up by nine per cent.", "Up by 9%."),
            ("From twelve point four percent to three point one percent.", "From 12.4% to 3.1%."),
            ("Between ten and fifteen percent.", "Between 10 and 15%."),
            ("Pay ten to fifteen dollars.", "Pay $10 to $15."),
            ("It is one point eight metres tall.", "It is 1.8 metres tall."),
            ("Use version two point five.", "Use version 2.5."),
            ("Use version two dot four dot one.", "Use version 2.4.1."),
            ("It is six dot.", "It is six dot."),
            ("Use version five.", "Use version 5."),
            ("We're on python three point twelve.", "We're on python 3.12."),
        ])
    }

    func testWritesATimeADateAndAYear() {
        assertWrites([
            ("My flight lands at six oh five in the morning.", "My flight lands at 6:05 in the morning."),
            ("Come at eight fifteen, a m to call.", "Come at 8:15 a.m. to call."),
            ("It closes at nine p. m on weekdays.", "It closes at 9 p.m. on weekdays."),
            ("It begins at 7.45 p.m. so test it.", "It begins at 7:45 p.m. so test it."),
            (
                "Compare the numbers for january twenty twenty five with these.",
                "Compare the numbers for January 2025 with these."
            ),
            ("Let's meet at three thirty.", "Let's meet at 3:30."),
            ("It starts at nine fifteen a. m. and ends at ten.", "It starts at 9:15 a.m. and ends at 10."),
            ("Come at five p. m.", "Come at 5 p.m."),
            ("The flight is at 6:45 p. m. on Friday.", "The flight is at 6:45 p.m. on Friday."),
            ("From two to four p.m.", "From 2 to 4 p.m."),
            ("The deadline is december twenty third.", "The deadline is December 23."),
            ("She was born on march fifth, nineteen ninety two.", "She was born on March 5, 1992."),
            ("On december twenty third twenty twenty six we ship.", "On December 23, 2026 we ship."),
            ("On the twenty first of january, twenty twenty seven.", "On the 21st of January, 2027."),
            ("Back in nineteen ninety nine, nobody had it.", "Back in 1999, nobody had it."),
            ("In two thousand and four we met.", "In 2004 we met."),
            ("On april fifth or sixth.", "On April 5 or 6."),
            ("The music of the nineteen eighties.", "The music of the 1980s."),
            ("On Tuesday the fourteenth.", "On Tuesday the 14th."),
            ("He came in forty second place.", "He came in 42nd place."),
            ("It's on the twenty third floor.", "It's on the 23rd floor."),
            ("A thirty second timeout.", "A 30-second timeout."),
        ])
    }

    func testWritesRangesAndCodes() {
        assertWrites([
            ("Call plus four four, two zero, seven nine four six, zero nine five eight.", "Call +44 20 7946 0958."),
            (
                "Try plus one, two one two, five five five, zero one seven eight, please.",
                "Try +1 212-555-0178, please."
            ),
            ("It is one eight hundred five five five zero one nine nine.", "It is 1-800-555-0199."),
            ("Give me ten to fifteen minutes.", "Give me 10 to 15 minutes."),
            ("Give me five to fifteen minutes.", "Give me 5 to 15 minutes."),
            ("Between twenty and thirty seconds.", "Between 20 and 30 seconds."),
            ("Two to three hundred people.", "200 to 300 people."),
            ("Ten to fifteen thousand people.", "10 to 15 thousand people."),
            ("Two to three million people.", "2 to 3 million people."),
            ("The ratio is sixteen by nine.", "The ratio is 16 by 9."),
            ("We are open twenty four seven.", "We are open 24/7."),
            ("It's a fifty fifty chance.", "It's a 50/50 chance."),
            ("Call five five five zero one four two.", "Call 555-0142."),
            ("My number is four one five, five five five, two six seven one.", "My number is 415-555-2671."),
            ("The end point returns four o' four.", "The end point returns 404."),
            ("Order number one two zero four five.", "Order number 12045."),
            ("Room two thousand and four.", "Room 2004."),
        ])
    }

    func testKeepsWhatIsNotANumberToWrite() {
        for text in [
            "Several hundred and fifty more came.",
            "Oh one two three, here we go.",
            "Zero, one, two, three, four, five, six, seven, eight, nine, ten.",
            "The second and the third of them came.",
            "We waited two minutes and left.",
            "The bus has twenty four zero four on it.",
            "I have five a day, one eight hundred meter run.",
            "One of them came at the last second.",
            "It is a one in a million chance.",
            "Give it a second, one two three, done.",
            "I told you a hundred times.",
            "He works nine to five and hates it.",
            "It's ten to nine, hurry up.",
            "It's twenty past eleven.",
            "Call me at half past ten.",
            "Flight one two three four five six seven eight nine ten eleven.",
            "We're having lunch at half twelve.",
            "I have two or three ideas.",
            "Give me five to ten minutes.",
            "We made it at the eleventh hour.",
            "One tenth of it is gone.",
            "We watched Ocean's Eleven.",
            "Thousands of people, hundreds of cars.",
            "We may second that.",
            "On second thoughts, the first one was fine.",
            "At one point five people left.",
            "Add three quarters of a cup.",
            "Two and a half hours later.",
            "Open `room twenty five` and src/twenty/five.",
            "Ten dom jest nowy.",
            "Six cents personnes.",
        ] {
            XCTAssertEqual(EnglishNumbers.write(text), text)
        }
    }

    /// The whole pipeline: the numbers survive the polisher as written.
    func testThePipelineWritesTheNumbers() {
        XCTAssertEqual(
            TextPipeline().process("um, we need twenty five chairs by december twenty third at three thirty p. m.").text,
            "We need 25 chairs by December 23 at 3:30 p.m."
        )
    }
}
