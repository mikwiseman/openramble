#!/usr/bin/env python3
"""Unit tests of the Russian label rule. Most pairs are real outputs of the two GigaAM-v3
variants on the Russian board's test sets; `CheckedByWhisper` tests the rule that keeps a
clip when Whisper large-v3-turbo says RNNT's words.

    python3 label/test_merge_ru.py         (any Python 3.10 or later; standard library only)
"""
from __future__ import annotations

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from merge_ru import check_wer, keys, label, merge, numbers_of  # noqa: E402


def words(text: str) -> list[str]:
    return text.split()


class Numbers(unittest.TestCase):
    def check(self, text, expected):
        self.assertEqual(numbers_of(words(text)), expected, text)

    def test_compound_numbers(self):
        self.check("две тысячи восемнадцатого", ["2018"])
        self.check("тысяча девятьсот девяносто девятом", ["1999"])
        self.check("двадцать две тысячи", ["22000"])
        self.check("миллион двести тысяч", ["1200000"])
        self.check("сто тысяч двести", ["100200"])
        self.check("десять тысяч", ["10000"])
        self.check("двухтысячном", ["2000"])
        self.check("тридцать девятый", ["39"])

    def test_a_part_that_cannot_continue_starts_the_next_number(self):
        self.check("семьсот двадцать четыре шестьсот тридцать четыре пятьдесят семь десять", ["724", "634", "57", "10"])
        self.check("двадцать двадцать", ["20", "20"])
        self.check("десять тридцать", ["10", "30"])
        self.check("тысяча тысяча", ["1000", "1000"])
        self.check("двадцатого второго", ["20", "2"])

    def test_zero_and_digit_strings(self):
        self.check("ноль девятнадцать", ["0", "19"])
        self.check("019", ["019"])
        self.check("7 млн", ["7000000"])
        self.check("10 000", ["10", "000"])

    def test_cases(self):
        self.check("двумястами пятьюдесятью", ["250"])
        self.check("семи миллионов", ["7000000"])
        self.check("сорока восьми", ["48"])

    def test_words_that_only_look_like_numbers_are_not_numbers(self):
        self.assertEqual(keys("стоит пятно семья"), ["стоит", "пятно", "семья"])


class Rule(unittest.TestCase):
    def kept(self, plain, e2e, expected):
        label, reason = merge(plain, e2e)
        self.assertIsNone(reason, f"{plain!r} / {e2e!r}")
        self.assertEqual(label, expected)
        self.assertEqual(keys(label), keys(plain), "the label must keep the plain variant's words")

    def dropped(self, plain, e2e, reason="words differ"):
        self.assertEqual(merge(plain, e2e), (None, reason))

    def test_punctuation_and_capitals_carry_over(self):
        self.kept("главу склонив потупя взор они в безмолвии расстались",
                  "Главу склонив, потупя взор, они в безмолвии расстались.",
                  "Главу склонив, потупя взор, они в безмолвии расстались.")

    def test_an_agreed_number_is_written_as_the_punctuated_variant_wrote_it(self):
        self.kept("я отправил сорок два файла", "Я отправил 42 файла.", "Я отправил 42 файла.")
        self.kept("переведи двенадцать тысяч девятьсот рублей", "Переведи 12 900 ₽.", "Переведи 12 900 рублей.")
        self.kept("сериал ты две тысячи восемнадцатого года", "Сериал ты 2018 года.", "Сериал ты 2018 года.")
        self.kept("а потом в восемь пятьдесят семь он скидывает", "А потом в 8:57 он скидывает",
                  "А потом в 8:57 он скидывает")
        self.kept("джой две тысячи четвертый год это часть чего", "Джой, 2004-й год — это часть чего?",
                  "Джой, 2004 год это часть чего?")
        self.kept("минут на десять пятнадцать", "Минут на 10—15.", "Минут на 10-15.")

    def test_however_the_digits_are_grouped(self):
        self.kept("семьсот двадцать четыре шестьсот тридцать четыре пятьдесят семь десять", "724 634 57 10",
                  "724 634 57 10")
        self.kept("салют перевести десять тысяч рублей в доллары", "Салют, перевести 10 000 ₽ в доллары.",
                  "Салют, перевести 10 000 рублей в доллары.")
        self.kept("триста пятьдесят шесть ноль девятнадцать", "356 019", "356 019")
        self.kept("пять семьсот шестьдесят три восемьсот двадцать семь шестнадцать восемьдесят один",
                  "Пять, 763, 827, 16, 81.", "Пять, 763, 827, 16, 81.")

    def test_a_number_written_in_words_keeps_the_plain_variants_words(self):
        self.kept("тридцать девятый заказ пожалуйста", "Тридцать девятый заказ, пожалуйста.",
                  "Тридцать девятый заказ, пожалуйста.")
        self.kept("одна из них", "Одну из них.", "Одна из них.")

    def test_signs_stay_words(self):
        self.kept("салют отправь пятьдесят рублей алексею", "Салют, отправь 50 ₽ Алексею.",
                  "Салют, отправь 50 рублей Алексею.")
        self.kept("сбер на сто процентов", "Сбер на 100%.", "Сбер на 100 процентов.")
        self.kept("посчитай восемь процентов от семи миллионов", "Посчитай 8% от 7 млн.",
                  "Посчитай 8 процентов от 7 млн.")
        self.kept("сделай сплит систему на двадцать градусов", "Сделай сплит-систему на 20°C.",
                  "Сделай сплит-систему на 20 градусов.")
        self.kept("заказать сметану двадцати процентной жирности", "Заказать сметану 20%-ной жирности.",
                  "Заказать сметану 20 процентной жирности.")
        self.kept("покажи сериальчик дело гастронома номер один", "Покажи сериальчик «Дело гастронома No 1».",
                  "Покажи сериальчик Дело гастронома номер 1.")
        self.kept("стоимость двадцати евро в американских долларах", "Стоимость €20 в американских долларах.",
                  "Стоимость 20 евро в американских долларах.")

    def test_abbreviated_units_equal_their_words(self):
        self.kept("джой включи таймер на один час", "Джой, включи таймер на 1 ч.", "Джой, включи таймер на 1 час.")
        self.kept("воды объемом ноль пять миллилитров", "Воды объёмом 0,5 мл.", "Воды объемом 0,5 миллилитров.")
        self.kept("заказать доставку картошки пять килограмм", "Заказать доставку картошки 5 кг.",
                  "Заказать доставку картошки 5 килограмм.")
        self.kept("пять утра я проснулся", "5:00 утра, я проснулся.", "5 утра, я проснулся.")

    def test_a_sign_never_makes_two_words_equal(self):
        self.dropped("сто рублей", "Сто рублям.")                      # both words: the forms must agree
        self.dropped("один час", "Одна часть.")
        self.dropped("пятьдесят часто", "50 ч.")                        # "часто" is not a form of "час"
        self.dropped("пять м", "5 метров.")                             # the plain variant writes no abbreviations

    def test_a_different_number_drops_the_clip(self):
        self.dropped("мне было шестнадцать лет", "Мне было 15 лет.")
        self.dropped("пять шестьсот семьдесят четыре пятьсот пятьдесят пятьдесят три один четыре", "56745504")
        self.dropped("триста пятьдесят шесть ноль девятнадцать восемьдесят ноль двенадцать", "356 019 80 12")
        self.dropped("пять утра", "5:30 утра.")

    def test_a_different_word_drops_the_clip(self):
        self.dropped("дикий пламень и яд отчаянной любви ужи текут в его крови",
                     "Дикий пламень и яд отчаянной любви уже текут в его крови.")
        self.dropped("и в мире старца утешенье", "И в мире старца утешение, но")
        self.dropped("перевести шестьсот тысяч канадских долларов", "Перевести $600 000 канадских.")  # word order
        self.dropped("покажи хантер киллер четыре кей", "Покажи Hunter Killer 4K.")

    def test_empty(self):
        self.dropped("", "", "empty")
        self.dropped("   ", "Да.", "empty")

    def test_only_marks_ultra_can_write(self):
        self.kept("сезон четырнадцать сериал дрянь часть тридцать один", "Сезон 14, сериал «Дрянь». Часть 31.",
                  "Сезон 14, сериал Дрянь. Часть 31.")
        self.kept("я мирно спал заря блеснула проснулся я подруги нет",
                  "Я мирно спал; заря блеснула… Проснулся я — подруги нет!",
                  "Я мирно спал, заря блеснула... Проснулся я подруги нет!")

    def test_a_sign_word_that_starts_a_sentence_is_capitalized(self):
        self.kept("уж было поздно двадцать четыре косаря", "Уж было поздно. 24 косаря.", "Уж было поздно. 24 косаря.")
        self.kept("готово проценты считаем", "Готово. % считаем.", "Готово. Проценты считаем.")

    def test_case_of_whole_words_and_yo(self):
        self.kept("переведи в втб", "Переведи в ВТБ.", "Переведи в ВТБ.")
        self.kept("уже зовет меня могила", "Уже зовёт меня могила.", "Уже зовет меня могила.")
        self.kept("кто то пришел", "Кто-то пришёл.", "Кто-то пришел.")


class TolerantE2ECheck(unittest.TestCase):
    """--check e2e with --max-diff: a long clip may differ in a word, a short one may not."""

    def test_a_long_clip_differing_in_one_word_keeps_rnnts_words(self):
        plain = " ".join(["слово"] * 39 + ["марксити"])                    # 40 units, two edits: 5%
        e2e = " ".join(["Слово"] * 39 + ["Марк", "Сити."])
        self.assertEqual(label(plain, e2e, e2e, 0.05), (plain, "plain", None))
        self.assertEqual(label(plain, e2e, e2e, 0.0)[2], "check differs")

    def test_a_short_clip_differing_in_one_word_is_dropped(self):
        self.assertEqual(label("мне было шестнадцать лет", "Мне было 15 лет.", "Мне было 15 лет.", 0.05)[2],
                         "check differs")

    def test_equal_units_give_the_written_form(self):
        self.assertEqual(label("я отправил сорок два файла", "Я отправил 42 файла.", "Я отправил 42 файла.", 0.05),
                         ("Я отправил 42 файла.", "written", None))


class CheckedByWhisper(unittest.TestCase):
    def test_kept_in_the_written_form_when_e2e_says_rnnts_words(self):
        self.assertEqual(label("я отправил сорок два файла", "Я отправил 42 файла.", "Я отправил 42 файла."),
                         ("Я отправил 42 файла.", "written", None))

    def test_kept_with_rnnts_words_when_e2e_says_other_words(self):
        plain = "переведи двенадцать тысяч рублей на карту"
        self.assertEqual(label(plain, "Переведи 12 000 ₽ на карточку.", "Переведи 12000 рублей на карту."),
                         (plain, "plain", None))
        self.assertEqual(label("уже зовёт меня могила", "Уже зовёт меня могилой.", "Уже зовёт меня могила."),
                         ("уже зовет меня могила", "plain", None))

    def test_whisper_writing_digits_and_signs_still_agrees(self):
        self.assertEqual(check_wer("сбер на сто процентов", "Сбер на 100%."), 0.0)
        self.assertEqual(check_wer("салют отправь пятьдесят рублей алексею", "Салют, отправь 50 ₽ Алексею."), 0.0)
        self.assertEqual(check_wer("а потом в восемь пятьдесят семь он скидывает", "А потом в 8:57 он скидывает"), 0.0)

    def test_a_different_word_or_number_drops_a_short_clip(self):
        self.assertEqual(label("мне было шестнадцать лет", "Мне было 16 лет.", "Мне было 15 лет."),
                         (None, None, "check differs"))
        self.assertEqual(label("включи хантер киллер", "Включи хантер киллер.", "Включи Hunter Killer."),
                         (None, None, "check differs"))

    def test_five_percent_of_rnnts_words_may_differ(self):
        plain = " ".join(["слово"] * 19 + ["конец"])                       # 20 units
        self.assertEqual(label(plain, plain, " ".join(["слово"] * 19 + ["конь"]))[1:], ("written", None))
        self.assertEqual(label(plain, plain, " ".join(["слово"] * 18 + ["слава", "конь"]))[2], "check differs")

    def test_empty(self):
        self.assertEqual(label("", "", "что-то"), (None, None, "empty"))
        self.assertEqual(label("да", "Да.", ""), (None, None, "check differs"))


if __name__ == "__main__":
    unittest.main(verbosity=2)
