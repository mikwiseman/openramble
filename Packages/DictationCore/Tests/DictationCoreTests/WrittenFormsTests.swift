import XCTest
@testable import DictationCore

/// The same cases as `written.rs`. The conformance fixtures check the two
/// against each other through the whole pipeline.
final class WrittenFormsTests: XCTestCase {
    /// What the recognizer writes for a spoken address or link, as a Mac voice
    /// read it, and the written form.
    func testWritesASpokenAddressAndLink() {
        for (input, expected) in [
            ("I like our page dash example.com slash help has it.", "I like our page dash example.com/help has it."),
            ("Order it from my dash garden dash shop.com, please.", "Order it from my-garden-shop.com, please."),
            ("Copy them, that's design dash team at fernhill.org.", "Copy them, that's design-team@fernhill.org."),
            ("My work address is j smith at northwind.co.uk.", "My work address is jsmith@northwind.co.uk."),
            ("It is at airbnb.com slash rooms slash four five one two.", "It is at airbnb.com/rooms/4512."),
            ("Send the contract to john.smith at example.com by Friday.", "Send the contract to john.smith@example.com by Friday."),
            ("My email is anna at gmail.com", "My email is anna@gmail.com"),
            ("My email is anna underscore lee at gmail dot com.", "My email is anna_lee@gmail.com."),
            ("Email maria at outlook.com and ask about the venue.", "Email maria@outlook.com and ask about the venue."),
            ("Send a copy to me and Maria at outlook. Dot com.", "Send a copy to me and maria@outlook.com."),
            ("Write to John.Smith at example dot com.", "Write to john.smith@example.com."),
            ("My email is john. Smith at example.com.", "My email is john.smith@example.com."),
            ("Go to github.com slash openramble slash releases.", "Go to github.com/openramble/releases."),
            ("Open localhost colon three thousand now.", "Open localhost:3000 now."),
            ("Her page is linkedin.com slash in slash maria dash lopez.", "Her page is linkedin.com/in/maria-lopez."),
            ("Sign up at my dash school.edu slash register.", "Sign up at my-school.edu/register."),
            ("Write to peter dash brown at company.co. Uk", "Write to peter-brown@company.co.uk"),
            ("Use Robert.green plus news at gmail.com.", "Use robert.green+news@gmail.com."),
            (
                "Write to info at acme.com and put press at acme.com in copy.",
                "Write to info@acme.com and put press@acme.com in copy."
            ),
            ("Read docs.python.org slash three.", "Read docs.python.org/3."),
            ("Open localhost colon 8080 slash admin.", "Open localhost:8080/admin."),
            ("The link is https colon slash slash openramble.app slash download.", "The link is https://openramble.app/download."),
            ("Paste https. Colon slash, slash ramble. Dot. Is.", "Paste https://ramble.is."),
            ("Open local host, colon 3000 slash api.", "Open localhost:3000/api."),
            ("Our blog moved to medium.com slash at waiwai.", "Our blog moved to medium.com/@waiwai."),
        ] {
            XCTAssertEqual(WrittenForms.write(input), expected, input)
            XCTAssertEqual(WrittenForms.write(expected), expected, "idempotent: \(input)")
        }
    }

    /// "at" that means where, a dot that is a dot, a file name the recognizer
    /// already wrote, and text in backticks stay as they are.
    func testKeepsWhatIsNotAnAddressOrLink() {
        for text in [
            "The best tool dash example.com",
            "We made a dash home at example.com.",
            "I bought it at amazon.com last week.",
            "Sign up at example.com and send me the link.",
            "Send it to me at example.com.",
            "Meet me at the station at five.",
            "There is a red dot on the map.",
            "Open billing.ts and fix the rounding bug.",
            "We slashed the budget by half.",
            "Look at `user at example.com` and src/app at github.com.",
            "Email the team at noon.",
            "The docs are at docs.python.org.",
        ] {
            XCTAssertEqual(WrittenForms.write(text), text)
        }
    }

    /// The whole pipeline: the address survives the polisher as written.
    func testThePipelineWritesTheAddress() {
        XCTAssertEqual(
            TextPipeline().process("Um, send it to anna at gmail.com, please.").text,
            "Send it to anna@gmail.com, please."
        )
    }
}
