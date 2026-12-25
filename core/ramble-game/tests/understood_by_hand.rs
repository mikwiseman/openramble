//! Cases that somebody else wrote than the one who wrote `understood`. An `x` is a word that was missed.
use ramble_game::understood::understood;

const EN: &[(&str, &str)] = &[
    ("steven", "stephen"),
    ("two hundred", "200"),
    ("nineteen", "19"),
    ("one", "1"),
    ("forty thousand", "40000"),
];
const RU: &[(&str, &str)] = &[
    ("сорок шесть", "46"),
    ("один", "1"),
    ("восемьдесят один", "81"),
];

#[test]
fn read_by_hand() {
    let cases: &[(&str, &str, &str, &str)] = &[
        // why, page, written, answer
        (
            "all",
            "The goose has a badge.",
            "the goose has a badge",
            ".....",
        ),
        (
            "one wrong letter",
            "Steven presses the buttons himself.",
            "Stephen presses the button himself",
            "...x.",
        ),
        (
            "plural is another word",
            "two goose names",
            "two geese names",
            ".x.",
        ),
        (
            "a word dropped in the middle",
            "it simply has strong opinions",
            "it has strong opinions",
            ".x...",
        ),
        (
            "two dropped",
            "the goose was there first",
            "the goose first",
            "..xx.",
        ),
        (
            "a word said twice",
            "take the lift now",
            "take take the the lift now",
            "....",
        ),
        (
            "a stranger in the middle",
            "take the lift now please",
            "take the once upon a time lift now please",
            ".....",
        ),
        ("nothing", "take the lift", "", "xxx"),
        (
            "only a stranger",
            "take the lift",
            "once upon a time",
            "xxx",
        ),
        (
            "a joined word",
            "the post man rang",
            "the postman rang",
            "....",
        ),
        (
            "a split word",
            "the postman rang",
            "the post man rang",
            "...",
        ),
        (
            "a curly apostrophe",
            "it isn\u{2019}t aggressive",
            "it isn't aggressive",
            "...",
        ),
        (
            "a dropped apostrophe",
            "it isn't aggressive",
            "It isnt aggressive.",
            "...",
        ),
        (
            "isn't is not is",
            "it isn't aggressive",
            "it is aggressive",
            ".x.",
        ),
        (
            "is not is another way to say it",
            "it isn't aggressive",
            "it is not aggressive",
            ".x.",
        ),
        (
            "two words as one number",
            "it took two hundred people",
            "it took 200 people",
            ".....",
        ),
        (
            "one number as two words",
            "it took 200 people",
            "it took two hundred people",
            "....",
        ),
        (
            "a wrong number",
            "it took two hundred people",
            "it took 300 people",
            "..xx.",
        ),
        (
            "forty thousand",
            "forty thousand geese",
            "40,000 geese",
            "...",
        ),
        (
            "a dash",
            "the goose \u{2014} again",
            "the goose again",
            "....",
        ),
        (
            "a dash beside a missed word",
            "the goose \u{2014} again",
            "the goose",
            "..xx",
        ),
        (
            "a dash at the end",
            "the goose \u{2014}",
            "the goose",
            "..x",
        ),
        (
            "capitals",
            "WRITE to the Landlord",
            "write to the landlord",
            "....",
        ),
        (
            "a hyphen",
            "a T-shirt for Steven",
            "a t shirt for steven",
            "....",
        ),
        (
            "the end only",
            "write to the landlord that there is a goose",
            "there is a goose",
            "xxxxx....",
        ),
        (
            "the beginning only",
            "write to the landlord that there is a goose",
            "write to the landlord",
            "....xxxxx",
        ),
        (
            "the wrong way round",
            "bread and grapes",
            "grapes and bread",
            "x.x",
        ),
    ];
    let russian: &[(&str, &str, &str, &str)] = &[
        ("ё", "ещё пришёл гусь", "еще пришел гусь", "..."),
        (
            "an ending",
            "у нас в лифте гусь",
            "у нас в лифт гусь",
            "...x.",
        ),
        ("сорок шесть", "сорок шесть гусей", "46 гусей", "..."),
        (
            "восемьдесят один",
            "квартира восемьдесят один",
            "квартира 81",
            "...",
        ),
        (
            "quotes",
            "слово «проблема» не пиши",
            "слово проблема не пиши",
            "....",
        ),
        ("не with a verb", "не пиши это", "непиши это", "..."),
        ("a small word", "и в лифте", "в лифте", "x.."),
        ("й is not и", "мой гусь", "мои гусь", "x."),
    ];
    let mut wrong = Vec::new();
    for (list, alike) in [(cases, EN), (russian, RU)] {
        for (why, page, written, answer) in list {
            let gives: String = understood(page, written, alike)
                .iter()
                .map(|is| if *is { '.' } else { 'x' })
                .collect();
            if gives != *answer {
                wrong.push(format!("{why}: {gives}, not {answer}"));
            }
        }
    }
    assert!(wrong.is_empty(), "{wrong:#?}");
}
