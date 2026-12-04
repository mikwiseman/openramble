#!/usr/bin/env python3
"""Unit tests of the Russian label rule. Most pairs are real outputs of the two GigaAM-v3
variants on the Russian board's test sets or on YouTube; `WrittenForm` tests how a clip whose
variants differ in a word still gets punctuation, capitals and digits; `CheckedByWhisper`
tests the rule that keeps a clip when Whisper large-v3-turbo says RNNT's words.

    python3 label/test_merge_ru.py         (any Python 3.10 or later; standard library only)
"""
from __future__ import annotations

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from merge_ru import check_wer, english_words, keys, label, merge, numbers_of, sounds_alike  # noqa: E402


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

    def test_a_long_clip_differing_in_one_word_keeps_rnnts_words_in_e2es_form(self):
        plain = " ".join(["слово"] * 39 + ["марксити"])                    # 40 units, two edits: 5%
        e2e = " ".join(["Слово"] * 39 + ["Марк", "Сити."])
        self.assertEqual(label(plain, e2e, e2e, 0.05), (" ".join(["Слово"] * 39 + ["Марксити."]), "aligned", None))
        self.assertEqual(label(plain, e2e, e2e, 0.0)[2], "check differs")

    def test_a_short_clip_differing_in_one_word_is_dropped(self):
        self.assertEqual(label("мне было шестнадцать лет", "Мне было 15 лет.", "Мне было 15 лет.", 0.05)[2],
                         "check differs")

    def test_equal_units_give_the_written_form(self):
        self.assertEqual(label("я отправил сорок два файла", "Я отправил 42 файла.", "Я отправил 42 файла.", 0.05),
                         ("Я отправил 42 файла.", "written", None))


class WrittenForm(unittest.TestCase):
    """Every kept label is written text. Where the variants differ in a word (within the rule),
    the two texts are aligned: agreed words take e2e's punctuation, capitals and digits, a word
    they differ in stays RNNT's with e2e's punctuation around it. Where e2e has no punctuation,
    Ultra's text is used the same way; where neither works, the clip is dropped."""

    def kept(self, plain, e2e, expected, form="aligned", ultra=None):
        self.assertEqual(label(plain, e2e, e2e, 0.05, ultra), (expected, form, None))
        self.assertEqual(keys(expected), keys(plain), "the label must keep the plain variant's words")

    def test_a_word_they_differ_in_stays_rnnts_with_e2es_marks(self):
        self.kept("в общем ребят это не относится к рану а относится в принципе ко всем сайтам потому что чаще всего "
                  "дается двадцать пять центов",
                  "В общем, ребят, это не относится к рану, а относится, в принципе, ко всем сайтам, потому что чаще "
                  "всего даётся 25 %.",
                  "В общем, ребят, это не относится к рану, а относится, в принципе, ко всем сайтам, потому что чаще "
                  "всего дается 25 центов.")

    def test_a_word_only_rnnt_heard_is_written_in_place(self):
        self.kept("ну вот мы и приехали домой и теперь можно отдохнуть после долгой дороги а завтра снова на работу "
                  "с утра пораньше",
                  "Вот мы и приехали домой. И теперь можно отдохнуть после долгой дороги, а завтра снова на работу с "
                  "утра пораньше.",
                  "Ну вот мы и приехали домой. И теперь можно отдохнуть после долгой дороги, а завтра снова на работу "
                  "с утра пораньше.")

    def test_a_word_only_e2e_heard_leaves_its_marks(self):
        self.kept("я пришел домой там никого не было и я лег спать потому что очень устал после работы и дороги вечером",
                  "Я пришёл домой. Ну, там никого не было, и я лёг спать, потому что очень устал после работы и дороги "
                  "вечером.",
                  "Я пришел домой. Там никого не было, и я лег спать, потому что очень устал после работы и дороги "
                  "вечером.")
        self.kept("это было очень давно сейчас все совсем иначе и мы живем в другом городе где много парков и тихих улиц",
                  "Это было очень давно, наверное. Сейчас всё совсем иначе, и мы живём в другом городе, где много "
                  "парков и тихих улиц.",
                  "Это было очень давно. Сейчас все совсем иначе, и мы живем в другом городе, где много парков и тихих "
                  "улиц.")

    def test_the_final_mark_ends_the_label(self):
        self.kept("мы долго ждали автобус на остановке но он так и не приехал поэтому пришлось идти пешком через весь "
                  "город ну",
                  "Мы долго ждали автобус на остановке, но он так и не приехал, поэтому пришлось идти пешком через "
                  "весь город.",
                  "Мы долго ждали автобус на остановке, но он так и не приехал, поэтому пришлось идти пешком через "
                  "весь город ну.")

    def test_a_clip_cut_mid_sentence_starts_in_lower_case(self):
        self.kept("заблудятся и не доберутся до цели но если вы будете истинный путь вы всегда будете уверены что "
                  "истинный путь лежит прямо перед вами итак если вы хотите познать свое истинное я надо практиковать",
                  "...пока заблудятся и не доберутся до цели. Но если вы будете истинный путь, вы всегда будете "
                  "уверены, что истинный путь лежит прямо перед вами. Итак, если вы хотите познать своё истинное «Я», "
                  "надо практиковать",
                  "заблудятся и не доберутся до цели. Но если вы будете истинный путь, вы всегда будете уверены, что "
                  "истинный путь лежит прямо перед вами. Итак, если вы хотите познать свое истинное Я, надо практиковать")

    def test_ultra_writes_the_form_when_e2e_has_no_punctuation(self):
        self.kept("да", "Да", "Да.", "ultra", ultra="Да.")
        self.kept("как он тебя", "Как он тебя", "Как он тебя?", "ultra", ultra="Как он тебя?")

    def test_ultra_writes_the_form_when_e2e_is_too_far_from_rnnt(self):
        plain = "переведи двенадцать тысяч рублей на карту"
        self.assertEqual(label(plain, "Переведи 12 000 ₽ на карточку.", "Переведи 12000 рублей на карту.",
                               ultra="Переведи 12 000 рублей на карту."),
                         ("Переведи 12 000 рублей на карту.", "ultra", None))

    def test_no_written_form_drops_the_clip(self):
        self.assertEqual(label("да", "Да", "Да"), (None, None, "no written form"))
        self.assertEqual(label("рсу", "РСУ", "РСУ", ultra="RSU"), (None, None, "english word not agreed"))
        self.assertEqual(label("здравствуйте", "Здравствуйте", "Здравствуйте", ultra="Здравствуй."),
                         (None, None, "no written form"))


class CheckedByWhisper(unittest.TestCase):
    def test_kept_in_the_written_form_when_e2e_says_rnnts_words(self):
        self.assertEqual(label("я отправил сорок два файла", "Я отправил 42 файла.", "Я отправил 42 файла."),
                         ("Я отправил 42 файла.", "written", None))

    def test_dropped_without_a_written_form_when_e2e_says_other_words(self):
        plain = "переведи двенадцать тысяч рублей на карту"
        self.assertEqual(label(plain, "Переведи 12 000 ₽ на карточку.", "Переведи 12000 рублей на карту."),
                         (None, None, "no written form"))
        self.assertEqual(label("уже зовёт меня могила", "Уже зовёт меня могилой.", "Уже зовёт меня могила."),
                         (None, None, "no written form"))

    def test_whisper_writing_digits_and_signs_still_agrees(self):
        self.assertEqual(check_wer("сбер на сто процентов", "Сбер на 100%."), 0.0)
        self.assertEqual(check_wer("салют отправь пятьдесят рублей алексею", "Салют, отправь 50 ₽ Алексею."), 0.0)
        self.assertEqual(check_wer("а потом в восемь пятьдесят семь он скидывает", "А потом в 8:57 он скидывает"), 0.0)

    def test_a_different_word_or_number_drops_a_short_clip(self):
        self.assertEqual(label("мне было шестнадцать лет", "Мне было 16 лет.", "Мне было 15 лет."),
                         (None, None, "check differs"))
        # Whisper alone wrote the name in Latin letters and no third model heard the clip.
        self.assertEqual(label("включи хантер киллер", "Включи хантер киллер.", "Включи Hunter Killer."),
                         (None, None, "english word not agreed"))
        self.assertEqual(label("включи хантер киллер", "Включи хантер киллер.", "Включи Hunter Killer.",
                               ultra="Включи Hunter Killer."), ("Включи Hunter Killer.", "written", None))

    def test_five_percent_of_rnnts_words_may_differ(self):
        plain = " ".join(["слово"] * 19 + ["конец"])                       # 20 units
        self.assertEqual(label(plain, plain + ".", " ".join(["слово"] * 19 + ["конь"]))[1:], ("written", None))
        self.assertEqual(label(plain, plain + ".", " ".join(["слово"] * 18 + ["слава", "конь"]))[2], "check differs")

    def test_empty(self):
        self.assertEqual(label("", "", "что-то"), (None, None, "empty"))
        self.assertEqual(label("да", "Да.", ""), (None, None, "check differs"))


class EnglishWords(unittest.TestCase):
    """English terms are written in Latin letters. GigaAM's plain variant never writes a Latin letter,
    so the word comes from the models that do: the e2e variant, Ultra and Whisper. It is written when
    two of them wrote it. The iPhone, WhatsApp, Wi-Fi, Univer News and justdelete.me texts are real
    outputs on YouTube clips of the study (~/.openramble/voice/train/labels/yodas-study/ru), some
    shortened; the other sentences are made up around words the models wrote there."""

    def test_a_word_two_models_wrote_is_kept_and_written(self):
        plain = "так вот при сбросе настроек с любого айфон стирается множество лишней информации"
        written = "Так вот, при сбросе настроек с любого iPhone стирается множество лишней информации."
        self.assertEqual(label(plain, written, written, ultra=written), (written, "written", None))
        plain = ("номер моего телефона на экране пиши в ватсап скину тебе подробное описание предложений которые есть на "
                 "сегодняшний день это лучшее предложение в городе таких нет")
        e2e = ("Номер моего телефона на экране. Пиши в WhatsApp, я скину тебе подробное описание предложений, которые есть "
               "на сегодняшний день. Это лучшее предложение в городе. Таких нет.")
        ultra = ("Номер моего телефона на экране. Пиши в WhatsApp, скину тебе подробное описание предложений, которое есть "
                 "на сегодняшний день. Это лучшее предложение в городе. Таких нет.")
        self.assertEqual(label(plain, e2e, e2e, ultra=ultra),
                         ("Номер моего телефона на экране. Пиши в WhatsApp, скину тебе подробное описание предложений, "
                          "которые есть на сегодняшний день. Это лучшее предложение в городе. Таких нет.", "aligned", None))

    def test_two_words_of_rnnt_for_a_word_with_a_hyphen(self):
        plain = "но к сожалению вай фай анализатор этого не выявил"
        e2e = "Но, к сожалению, Wi-Fi-анализатор этого не выявил."
        self.assertEqual(label(plain, e2e, e2e, ultra="Но, к сожалению, Wi-Fi анализатор этого не выявил."),
                         ("Но, к сожалению, Wi-Fi-анализатор этого не выявил.", "written", None))

    def test_letters_said_one_by_one(self):
        plain = "отсканируйте кью ар код и отправьте эс эм эс"
        e2e = "Отсканируйте QR-код и отправьте SMS."
        self.assertEqual(label(plain, e2e, e2e, ultra="Отсканируйте QR-код и отправьте SMS.")[0],
                         "Отсканируйте QR-код и отправьте SMS.")

    def test_the_spelling_is_the_one_two_models_agree_on(self):
        # e2e spells English badly: here it wrote "contrul". Ultra and Whisper wrote Ctrl.
        plain = "чтобы отменить действие нажимаем контрол зет и возвращаемся назад"
        e2e = "Чтобы отменить действие, нажимаем contrul Z и возвращаемся назад."
        text, form, reason = label(plain, e2e, e2e, ultra="Чтобы отменить действие, нажимаем Ctrl Z и возвращаемся назад.",
                                   english="Чтобы отменить действие, нажимаем Ctrl+Z и возвращаемся назад.")
        self.assertEqual((text, reason), ("Чтобы отменить действие, нажимаем Ctrl Z и возвращаемся назад.", None))

    def test_ultra_and_whisper_agree_where_e2e_wrote_cyrillic(self):
        plain = "скачайте браузер хром и откройте настройки"
        self.assertEqual(label(plain, "Скачайте браузер Хром и откройте настройки.", "Скачайте браузер Хром и откройте настройки.",
                               ultra="Скачайте браузер Chrome и откройте настройки.",
                               english="Скачайте браузер Chrome и откройте настройки.")[0],
                         "Скачайте браузер Chrome и откройте настройки.")

    def test_a_word_rnnt_did_not_write_at_all(self):
        plain = "сегодня поговорим про и про то как их покупать на бирже"
        e2e = "Сегодня поговорим про NFT и про то, как их покупать на бирже."
        self.assertEqual(label(plain, e2e, e2e, ultra="Сегодня поговорим про NFT и про то, как их покупать на бирже.")[0],
                         "Сегодня поговорим про NFT и про то, как их покупать на бирже.")

    def test_a_word_only_one_model_wrote_drops_the_clip_until_a_third_model_has_heard_it(self):
        plain = "валерия муратова леонард давлетьяров универ ньюс"
        e2e = "Валерия Муратова, Леонардо Влетьяров, Univer News"
        ultra = "Валерия Муратова, Ленардо Влетьяров, Универньюз."
        self.assertEqual(label(plain, e2e, e2e, ultra=ultra), (None, None, "english word not agreed"))
        self.assertEqual(label("рсу", "РСУ", "РСУ", ultra="RSU"), (None, None, "english word not agreed"))

    def test_with_a_third_opinion_a_word_one_model_wrote_in_latin_letters_stays_rnnts(self):
        # Ultra wrote the Russian abbreviation in Latin letters; e2e and Whisper did not.
        self.assertEqual(label("это здание рсу", "Это здание РСУ.", "Это здание РСУ.", ultra="Это здание RSU.",
                               english="Это здание РСУ."), ("Это здание РСУ.", "written", None))
        # e2e wrote it in Latin letters and the others did not: the same sounds, so the clip is kept in RNNT's words.
        self.assertEqual(label("обратитесь к врачу орл", "Обратитесь к врачу ORL.", "Обратитесь к врачу ORL.",
                               ultra="Обратитесь к врачу ОРЛ.", english="Обратитесь к врачу ЛОР.")[0],
                         "Обратитесь к врачу ОРЛ.")

    def test_a_name_only_partly_agreed_drops_the_clip(self):
        # Real outputs on Golos and SOVA clips: "The Gaming" has two votes and "Lemon" one, "Night" two and "Life" one.
        self.assertEqual(label("у тебя найдется последняя часть зе гейминг лемон",
                               "У тебя найдётся последняя часть The Gaming Lemon?", "У тебя найдётся последняя часть The Gaming Lemon?",
                               ultra="У тебя найдется последняя часть Зе Гейминг Лэмон?",
                               english="У тебя найдется последняя часть The Gaming Clemman."),
                         (None, None, "english word not agreed"))
        self.assertEqual(label("ну оно до сих пор есть найт лайф по моему найт лайф да",
                               "Ну, оно до сих пор есть Night Life, по-моему. Night Life, да.",
                               "Ну, оно до сих пор есть Night Life, по-моему. Night Life, да.",
                               ultra="Ну, оно до сих пор есть, Night Live, по-моему. Night Live, да.",
                               english="ну а ну да сих пор есть nightlife по моему nightlife да")[2], "english word not agreed")

    def test_a_word_beside_the_english_word_is_not_swallowed(self):
        # Real outputs on a Golos clip. "вэ" is not part of YouTube, and "TV" has one vote.
        plain = "песня фанни картунс тэ вэ ютьюб"
        self.assertEqual(english_words(plain, ["Песня Fanny Cartoons и YouTube.", "Песня Фанни Картунс Тэ вэ ютьюб.",
                                               "Песня Паникартунц, ТВ, YouTube."]),
                         ("песня фанни картунс тэ вэ YouTube", None))
        self.assertTrue(sounds_alike("qr", "кьюар"))
        self.assertFalse(sounds_alike("tv", "вэ"))
        self.assertFalse(sounds_alike("wow", "лов"))

    def test_a_web_address_drops_the_clip(self):
        plain = "с помощью ресурса джаст делит точка ми вы можете попасть прямо на страницу"
        self.assertEqual(label(plain, "С помощью ресурса jazDelit.me вы можете попасть прямо на страницу.",
                               "С помощью ресурса jazDelit.me вы можете попасть прямо на страницу.",
                               ultra="С помощью ресурса justdelete.me вы можете попасть прямо на страницу.",
                               english="С помощью ресурса justdelete.me вы можете попасть прямо на страницу."),
                         (None, None, "web address"))

    def test_gigaams_sign_for_a_number_is_not_an_english_word(self):
        self.assertEqual(label("дом номер пять", "Дом No 5.", "Дом No 5.")[0], "Дом номер 5.")

    def test_sounds_alike(self):
        for latin, cyrillic in (("iphone", "айфон"), ("whatsapp", "ватсап"), ("children", "чилдрин"), ("flight", "флайт"),
                                ("google", "гугл"), ("youtube", "ютуб"), ("windows", "виндовс"), ("qr", "кьюар"),
                                ("sms", "эсэмэс"), ("nft", "энэфти"), ("dvd", "дивиди"), ("ctrl", "контрол"),
                                ("it", "айти"), ("c", "ц"), ("d", "д"), ("z", "зет"), ("contrul", "контрол"),
                                ("linkidin", "линкедин"), ("webmoney", "вебмани")):
            self.assertTrue(sounds_alike(latin, cyrillic), f"{latin} / {cyrillic}")
        for latin, cyrillic in (("iphone", "телефон"), ("google", "яндекс"), ("it", "он"), ("windows", "окна"),
                                ("chrome", "браузер"), ("c", "д")):
            self.assertFalse(sounds_alike(latin, cyrillic), f"{latin} / {cyrillic}")
        self.assertTrue(sounds_alike("ctrl", "contrul"))

    def test_english_words_gives_rnnts_text_with_the_agreed_words(self):
        self.assertEqual(english_words("пиши в ватсап", ["Пиши в WhatsApp.", "Пиши в WhatsApp."]), ("пиши в WhatsApp", None))
        self.assertEqual(english_words("пиши в ватсап", ["Пиши в Ватсап.", None]), ("пиши в ватсап", None))
        self.assertEqual(english_words("через вай фай", ["Через Wi-Fi.", "Через wifi.", "Через Wi-Fi."]), ("через Wi-Fi", None))


if __name__ == "__main__":
    unittest.main(verbosity=2)
