/// A digit said as a word. One reading writes "seven" where another writes "7".
enum SpokenDigit {
    static let values: [[Unicode.Scalar]: [Unicode.Scalar]] = {
        let words = [
            "ноль zero oh", "один одна one", "два две two", "три three", "четыре four",
            "пять five", "шесть six", "семь seven", "восемь eight", "девять nine",
        ]
        return Dictionary(uniqueKeysWithValues: words.enumerated().flatMap { digit, said in
            said.split(separator: " ").map { (Array($0.unicodeScalars), Array(String(digit).unicodeScalars)) }
        })
    }()
}
