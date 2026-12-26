/// The numbers above the words: what Whisper is told, and the times it writes.
struct Marks {
    let end = Vocabulary.count
    let start = Vocabulary.count + 1
    let languages: Range<Int>
    let translate, transcribe, startOfModel, startOfPrompt, noSpeech, noTimes: Int
    /// 0.00 seconds. The next number is 0.02 seconds, and so on.
    let times: Int

    init(languages count: Int) {
        languages = (start + 1)..<(start + 1 + count)
        translate = languages.upperBound
        transcribe = translate + 1
        startOfModel = translate + 2
        startOfPrompt = translate + 3
        noSpeech = translate + 4
        noTimes = translate + 5
        times = translate + 6
    }

    /// What stands before the text: what was written so far, if anything, then the
    /// start, the language and the task.
    func opening(language: Int, after prompt: ArraySlice<Int>, context: Int) -> [Int] {
        let before = prompt.isEmpty ? [] : [startOfPrompt] + prompt.suffix(context / 2 - 1)
        return before + [start, languages.lowerBound + language, transcribe]
    }

    /// In the order of their numbers.
    static let languages = """
        en zh de es ru ko fr ja pt tr pl ca nl ar sv it id hi fi vi he uk el ms cs ro da hu ta no th ur hr bg lt \
        la mi ml cy sk te fa lv bn sr az sl kn et mk br eu is hy ne mn bs kk sq sw gl mr pa si km sn yo so af oc \
        ka be tg sd gu am yi lo uz fo ht ps tk nn mt sa lb my bo tl mg as tt haw ln ha ba jw su yue
        """.split(separator: " ").map(String.init)
}
