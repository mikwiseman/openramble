import XCTest
@testable import DictationCore

/// The measurement behind `NameSpelling`: do names come out right, and does
/// ordinary speech stay as it was said.
///
/// Three parts, all from made-up sentences. Fourteen sentences that hold a
/// name, six ordinary ones that hold the real word a name sounds like
/// ("the first test flight"), and a page of everyday sentences. Eight macOS
/// system voices read the first twenty, and `heard` is what the shipped model
/// wrote with the seventeen names taught to it. Synthetic voices, not people:
/// a direction, not a score.
///
/// The numbers are pinned exactly, so a change that moves one has to say so.
final class NameSpellingProbeTests: XCTestCase {
    /// The names a person would have taught: said and written the same way.
    private static let names = [
        "Qwen", "Claude Code", "Antigravity", "Product Hunt", "Hyperstack", "Codex", "Opus", "TestFlight",
        "Parakeet", "ElevenLabs", "Gemini", "Hugging Face", "OpenRamble", "MCP", "Claude", "Cursor", "Whisper",
    ]

    /// The names each of the first fourteen sentences holds: 18 a voice, 144 in all.
    private static let said: [[String]] = [
        ["Qwen"], ["Claude Code"], ["Antigravity"], ["Product Hunt"], ["Hyperstack"], ["Codex"], ["Opus"],
        ["TestFlight"], ["Parakeet", "Whisper"], ["ElevenLabs"], ["Gemini", "Qwen", "Claude"], ["Hugging Face"],
        ["OpenRamble", "Cursor"], ["MCP"],
    ]

    private static let sentencesAVoice = 20

    /// What the model wrote, voice by voice, twenty lines each.
    private static let heard: [String] = [
        // Voice 1
        "I tested Quint3 on this task and it was fast.",
        "Ask Claude Code to fix the failing test.",
        "Open the project in anti-gravity and run it.",
        "We launch on Product Hunt next Tuesday.",
        "Rent one more machine on Hyperstack tonight.",
        "The Codex agent wrote this function.",
        "Run multiple Opus agents on the research.",
        "Upload the new build to test flight.",
        "Compare Parakeet with Whisper on the same clips.",
        "The voice was made with 11 labs.",
        "Compare Gemini with Quinn and Claude.",
        "Put the weights on hugging face under an open license.",
        "OpenRamble types what I say into cursor.",
        "The MCP server gives the agent new tools.",
        "The Queen visited the city on Tuesday.",
        "The cloud covered the whole sky by noon.",
        "Old video codex waste a lot of space.",
        "She opposed agents of change all her life.",
        "The first test flight lasted nine minutes.",
        "He gave me a hand with the product.",
        // Voice 2
        "I tested Quen 3 on this task and it was fast.",
        "Ask Claude Code to fix the failing test.",
        "Open the project in Antigravity and run it.",
        "We launch on Product Hunt next Tuesday.",
        "Rent one more machine on hyperstactonite.",
        "The codex agent wrote this function.",
        "Run multiple Opus agents on the research.",
        "Upload the new build to test flight.",
        "Compare Parakeet Whisper on the same clips.",
        "The voice was made with 11 labs.",
        "Compare Gemini with Quen and Claude.",
        "Put the weights on hugging face under an open license.",
        "OpenRamble types what I say into cursor.",
        "The MCP server gives the agent new tools.",
        "The Queen visited the city on Tuesday.",
        "The cloud covered the whole sky by noon.",
        "Old video codecs waste a lot of space.",
        "She opposed agents of change all her life.",
        "The first test flight lasted nine minutes.",
        "He gave me a hand with the product.",
        // Voice 3
        "I tested Quen3 on this task and it was fast.",
        "Ask Claude Code to fix the failing test.",
        "Open the project in anti-gravity and run it.",
        "We launch on Product Hunt next Tuesday.",
        "Rent one more machine on Hyperstack tonight.",
        "The codex agent wrote this function.",
        "Run multiple Opus agents on the research.",
        "Upload the new build to test flight.",
        "Compare Parakeet with Whisper on the same clips.",
        "The voice was made with 11 labs.",
        "Compare Gemini with Quinn and Claude.",
        "Put the weights on hugging face under an open license.",
        "OpenRamble types what I say into cursor.",
        "The MCP server gives the agent new tools.",
        "The Queen visited the city on Tuesday.",
        "The cloud covered the whole sky by noon.",
        "Old video codecs waste a lot of space.",
        "She opposed agents of change all her life.",
        "The first test flight lasted nine minutes.",
        "He gave me a hand with the product.",
        // Voice 4
        "I tested Quen 3 on this task and it was fast.",
        "Ask Claude Code to fix the failing test.",
        "opened the project in anti-gravity and runners.",
        "We launch on Product Hunt next Tuesday.",
        "Rent one more machine on Hyperstack tonight.",
        "The codex agent wrote this function.",
        "Run multiple Opus agents on the research.",
        "Upload the new build to test flight.",
        "Compare Parakeet with Whisper on the same clips.",
        "The voice was made with 11 labs.",
        "Compare Gemini with Quen and Claude.",
        "Put the weights on hugging face under an open license.",
        "OpenRamble types what I say into cursor.",
        "The MCP server gives the agent new tools.",
        "The Queen visited the city on Tuesday.",
        "The cloud covered the whole sky by noon.",
        "Old video codecs waste a lot of space.",
        "She opposed agents of change all her life.",
        "The first test flight lasted 9 minutes.",
        "He gave me a hand with the product.",
        // Voice 5
        "I tested Gwen 3 on this task and it was fast.",
        "Ask Claude Code to fix the failing test.",
        "Open the project in anti-gravity and run it.",
        "We launch on Product Hunt next Tuesday.",
        "Rent one more machine on Hyperstack tonight.",
        "The codex agent wrote this function.",
        "run multiple Opus agents on the research.",
        "Upload the new build to test fly it.",
        "Compare Parakeet with Whisper on the same clips.",
        "The voice was made with 11 labs.",
        "Compare Gemini with Quinn and Claude.",
        "put the weights on hugging face under an open li seines.",
        "OpenRamble types what I say into cursor.",
        "The MCP server gives the agent new tools.",
        "The Queen visited the city on Tuesday.",
        "The cloud covered the whole sky by noon.",
        "Old video codecs waste a lot of space.",
        "She opposed agents of change all her life.",
        "the first test fly it lasted 9 minutes.",
        "He gave me a hand with the product.",
        // Voice 6
        "I tested Quen 3 on this task and it was fast.",
        "Ask Claude Code to fix the failing test.",
        "Open the project in antigravity and run it.",
        "We launch on Product Hunt next Tuesday.",
        "Rent one more machine on Hyperstack tonight.",
        "The codex agent wrote this function.",
        "run multiple Opus agents on the research.",
        "Upload the new build to test flight.",
        "Compare Parakeet with Whisper on the same clips.",
        "The voice was made with 11 labs.",
        "Compare Gemini with Quinn and Claude.",
        "Put the weights on hugging face under an open license.",
        "OpenRamble types what I say into cursor.",
        "The MCP server gives the agent new tools.",
        "The Queen visited the city on Tuesday.",
        "The cloud covered the whole sky by noon.",
        "Old video codecs waste a lot of space.",
        "She opposed agents of change all her life.",
        "The first test flight lasted nine minutes.",
        "He gave me a hand with the product.",
        // Voice 7
        "I tested Gemini on this task and it was vast.",
        "Ask clone code to fix the failing test.",
        "Open the project in anti-gravity and run it.",
        "We launch on product on next Tuesday.",
        "Rent one more machine on hyperstat night.",
        "The codex isn't wrote this function.",
        "Run multiple opactions on your research.",
        "Upload the new build to test flight.",
        "Compare Parakeet Whisper on the same glyphs.",
        "The voice was made with 11 labs.",
        "Compare them and I was grown in clothes.",
        "put the weights on Hugging Face under an open license.",
        "",
        "The MCP server gives the a to new tools.",
        "",
        "The cloud covered the whole sky by noon.",
        "Old video codex waste a lot of things.",
        "She opposed Aidens of all her life.",
        "The first test flight lasted 9 minutes.",
        "",
        // Voice 8
        "I tested Gwen 3 on this task and it was fast.",
        "Add closed code to fix the failure test.",
        "Open the project and anti-gravity and run it.",
        "We launch on Product Hunt next Tuesday.",
        "Ran one more machine on hyperstack night.",
        "the codex agent wrote this function.",
        "Run multiple Opus agents on your research.",
        "Upload the new build test flight.",
        "Compare Parakeet Whisper on the same clips.",
        "",
        "Compare Gemini with Gwen and Claude.",
        "Put the weights on hooking face under an open license.",
        "",
        "",
        "The Queen visited the city on two days.",
        "The cloud covered the whole sky by noon.",
        "Old video codex ways to Lottum space.",
        "She opposed agents of change all her life.",
        "The first test flight lasted nine minutes.",
        "He gave me a hand with the product.",
    ]

    private static var taught: [DictionaryReplacement] {
        names.map { DictionaryReplacement(spoken: $0, written: $0) }
    }

    /// The dictionary as the Mac, Windows, Linux and Android apps hand it over:
    /// the person's names and the built-in developer words together.
    private static var taughtWithBuiltIn: [DictionaryReplacement] {
        StarterDictionary.developer + taught
    }

    private func written(_ dictionary: [DictionaryReplacement], spelling: Bool) -> [String] {
        // The Cyrillic sound pass has nothing to do in English text, so the
        // switch for guessing is exactly the switch for this pass.
        let pipeline = TextPipeline(replacements: dictionary, phoneticMatching: spelling)
        // Eight voices often wrote the same line; each one is processed once.
        var seen: [String: String] = [:]
        return Self.heard.map { line in
            if let text = seen[line] { return text }
            let text = pipeline.process(line).text
            seen[line] = text
            return text
        }
    }

    /// A whole word, capitals and all: "Codex" is right and "codex" is not.
    private func holds(_ text: String, _ name: String) -> Bool {
        let pattern = "(?<![A-Za-z0-9])" + NSRegularExpression.escapedPattern(for: name) + "(?![A-Za-z0-9])"
        return text.range(of: pattern, options: .regularExpression) != nil
    }

    private func namesRight(_ lines: [String]) -> Int {
        var right = 0
        for (index, line) in lines.enumerated() {
            let sentence = index % Self.sentencesAVoice
            guard sentence < Self.said.count else { continue }
            right += Self.said[sentence].filter { holds(line, $0) }.count
        }
        return right
    }

    private func ordinary(_ lines: [String]) -> [String] {
        lines.enumerated().filter { $0.offset % Self.sentencesAVoice >= Self.said.count }.map(\.element)
    }

    // MARK: - Part one: names

    func testBeforeThisPassTheSeventeenNamesGave92Of144() {
        XCTAssertEqual(Self.heard.count, 160)
        XCTAssertEqual(namesRight(written(Self.taught, spelling: false)), 92)
        XCTAssertEqual(namesRight(written(Self.taughtWithBuiltIn, spelling: false)), 92)
    }

    func testTheSeventeenNamesAloneGive98Of144() {
        // "anti-gravity" in six clips. "test flight" and "11 labs" have no
        // dictionary word beside them here, so they wait for a reason.
        XCTAssertEqual(namesRight(written(Self.taught, spelling: true)), 98)
    }

    func testWithTheBuiltInWordsTheyGive105Of144() {
        // "Upload the new build to test flight": "build" is a dictionary word.
        XCTAssertEqual(namesRight(written(Self.taughtWithBuiltIn, spelling: true)), 105)
    }

    // MARK: - Part two: the real word was meant

    func testNoOrdinarySentenceOfTheProbeIsRewritten() {
        for dictionary in [Self.taught, Self.taughtWithBuiltIn] {
            let before = ordinary(written(dictionary, spelling: false))
            let after = ordinary(written(dictionary, spelling: true))
            XCTAssertEqual(before.count, 48)
            XCTAssertEqual(after, before)
        }
    }

    func testARealWordBesideNoDictionaryWordIsKept() {
        // Phrases whose letters are a product's name, said as ordinary speech.
        let products = [
            "TestFlight", "FaceTime", "PowerPoint", "AirDrop", "Dropbox", "YouTube", "LinkedIn", "WhatsApp",
            "Together", "OnePlus", "Typeless", "Midjourney", "Cloudflare", "ElevenLabs", "SoundCloud",
            "RedMadRobot",
        ].map { DictionaryReplacement(spoken: $0, written: $0) }
        let dictionary = StarterDictionary.developer + products
        let sentences = [
            "The first test flight lasted nine minutes.",
            "I need more face time with my daughter this week.",
            "At that power point the cable was loose.",
            "They planned an air drop of food over the valley.",
            "Leave the keys in the drop box by the door.",
            "Did you tube down the river last summer?",
            "The two rooms are linked in a strange way.",
            "I asked her whats app she was talking about.",
            "I want to get her a present for Friday.",
            "Give me one plus the two you owe me.",
            "If you type less you will think more.",
            "We stopped mid journey to eat by the lake.",
            "A cloud flare lit the whole sky for a second.",
            "There are eleven labs in the science wing.",
            "We counted 11 labs on that floor of the hospital.",
            "The sound cloud of the organ filled the church.",
            "The red mad robot scared the children at the fair.",
        ]
        let on = TextPipeline(replacements: dictionary)
        let off = TextPipeline(replacements: dictionary, phoneticMatching: false)
        for sentence in sentences {
            XCTAssertEqual(on.process(sentence).text, off.process(sentence).text)
        }
    }

    // MARK: - Part three: everyday sentences

    func testEverydaySentencesComeOutAsTheyWentIn() {
        let more = [
            "FaceTime", "PowerPoint", "AirDrop", "Dropbox", "YouTube", "LinkedIn", "WhatsApp", "Together",
            "OnePlus", "Typeless", "Midjourney", "DeepSeek", "Cloudflare", "Playwright", "OpenAI", "ChatGPT",
            "SoundCloud", "RedMadRobot", "Notion", "Linear", "Slack", "Figma", "Vercel", "Supabase", "Telegram",
            "iPhone", "MacBook", "AirPods", "PostgreSQL", "FastConformer", "SwiftUI", "WaiWai", "Bauspiel",
        ]
        let dictionary = StarterDictionary.developer
            + (Self.names + more).map { DictionaryReplacement(spoken: $0, written: $0) }
        let sentences = [
            "Good morning, I will be ten minutes late today.",
            "Can you send me the address of the restaurant?",
            "We should meet on Thursday after lunch and talk it over.",
            "The weather was cold, so we stayed in and read all day.",
            "Please remind me to call the dentist tomorrow at nine.",
            "I think the second option is better, but it costs more.",
            "She said that the train leaves from platform four at six.",
            "Thank you for the quick reply, that answers my question.",
            "Let us move the meeting to next week, same time.",
            "He is not sure whether the shop is open on Sunday.",
            "The children played outside until it got dark.",
            "I have attached the file you asked for last night.",
            "Could you check the numbers in the second table again?",
            "It took three hours to drive there and four to come back.",
            "My phone was off, sorry, I only saw your message now.",
            "We need two more chairs and a bigger table for the guests.",
            "The report is almost done, I will finish it by Friday.",
            "Turn left after the bridge and go straight for a mile.",
            "No, I did not mean that, I meant the first one.",
            "Her new book is about a family that moves to the sea.",
            "The first version was slow, and the second one is much faster.",
            "Push the change to the branch and open a pull request when the build is green.",
            "After the review we will merge it and cut a release on Monday.",
            "The deploy failed in staging, so do not touch production yet.",
            "Add an endpoint to the API and keep the old one for a while.",
            "The model is small enough to run on a phone without a network.",
            "Write a short test first, then make it pass, then clean up.",
            "I want the page to be simple, with one idea and a lot of space.",
            "The backend is fine, the problem is in the frontend cache.",
            "We had two people on call, and neither of them saw the alert.",
            "Twenty people came, eleven stayed for the whole talk.",
            "It is a well-known fact that nine-year-old boys never sit still.",
            "The so-called quick fix took the whole of a two-day sprint.",
            "A part of the anti-war march went past the old town hall.",
            "Out-of-date maps are worse than no maps at all.",
            "The mother-in-law joke was not as funny the third time.",
        ]
        let on = TextPipeline(replacements: dictionary)
        let off = TextPipeline(replacements: dictionary, phoneticMatching: false)
        for sentence in sentences {
            XCTAssertEqual(on.process(sentence).text, off.process(sentence).text)
        }
    }
}
