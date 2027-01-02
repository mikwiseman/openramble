"""Тесты score.py: ловят порчу расстояния правок, нормализации и счёта «цель молчит».
Каждый тест называет, что охраняет. Запуск: python3 _test_score.py. updated: 2026-12-16"""
import unittest, os, json, tempfile, io, contextlib
import score as S_mod
from score import norm, ed, score

class T(unittest.TestCase):
    def test_norm_case_punct_yo(self):
        """Охраняет: регистр, пунктуация и ё=е не должны давать ложных ошибок."""
        self.assertEqual(norm("Ёлка, ЕЛКА!"), ["елка", "елка"])
    def test_norm_lone_apostrophe_is_not_word(self):
        """Охраняет: одинокий апостроф или пунктуация не считаются выданным словом; don't остаётся одним словом."""
        self.assertEqual(norm("'"), [])
        self.assertEqual(norm("don't stop"), ["don't", "stop"])
        self.assertEqual(norm("___ a_b"), ["a", "b"])  # подчёркивание не буква и не слово
    def test_ed_basic(self):
        """Охраняет: замена, вставка и удаление стоят ровно 1."""
        self.assertEqual(ed(list("abc"), list("abc")), 0)
        self.assertEqual(ed(list("abc"), list("axc")), 1)
        self.assertEqual(ed(list("ab"), list("abc")), 1)
        self.assertEqual(ed(list("abc"), list("ac")), 1)
        self.assertEqual(ed([], list("abc")), 3)
    def test_wer_counts(self):
        """Охраняет: ошибки делятся по условию и языку, знаменатель = слова эталона."""
        man = [dict(id='a', cond='clean', lang='en', ref='one two three four')]
        out = {'a_clean': dict(text='one too three')}
        S = score(man, out)
        self.assertEqual(S['clean|en'], [2, 4, 1])
        self.assertEqual(S['clean|all'], [2, 4, 1])
    def test_wer_accumulates_across_clips_and_languages(self):
        """Охраняет: ошибки и слова суммируются по клипам, язык и общий итог считаются раздельно."""
        man = [dict(id='a', cond='clean', lang='en', ref='one two three'),
               dict(id='b', cond='clean', lang='ru', ref='раз два'),
               dict(id='c', cond='clean', lang='en', ref='four five')]
        out = {'a_clean': dict(text='one two'), 'b_clean': dict(text='раз три'), 'c_clean': dict(text='')}
        S = score(man, out)
        self.assertEqual(S['clean|en'], [3, 5, 2])
        self.assertEqual(S['clean|ru'], [1, 2, 1])
        self.assertEqual(S['clean|all'], [4, 7, 3])
    def test_both_silent_conditions_same_triple(self):
        """Охраняет: bgonly и noise считаются одинаково тройкой [слов, клипов, с текстом], без перекоса одного из них."""
        for cond in ('bgonly', 'noise'):
            man = [dict(id='a', cond=cond, lang='en', ref=''), dict(id='b', cond=cond, lang='en', ref='')]
            out = {f'a_{cond}': dict(text='two words'), f'b_{cond}': dict(text='')}
            self.assertEqual(score(man, out)[cond], [2, 2, 1])
    def test_conditions_stay_separate(self):
        """Охраняет: разные речевые условия (clean, snr0) не сливаются в одно ведро."""
        man = [dict(id='a', cond='clean', lang='en', ref='one two'), dict(id='a', cond='snr0', lang='en', ref='one two')]
        out = {'a_clean': dict(text='one two'), 'a_snr0': dict(text='zero')}
        S = score(man, out)
        self.assertEqual(S['clean|all'], [0, 2, 1])
        self.assertEqual(S['snr0|all'], [2, 2, 1])
    def test_silent_target_counts_words(self):
        """Охраняет: при молчащей цели любое слово = выданное; пустой ответ не считается текстом."""
        man = [dict(id='a', cond='bgonly', lang='en', ref=''), dict(id='b', cond='bgonly', lang='en', ref='')]
        out = {'a_bgonly': dict(text='hello big world'), 'b_bgonly': dict(text='')}
        self.assertEqual(score(man, out)['bgonly'], [3, 2, 1])
    def test_noise_separate(self):
        """Охраняет: noise не смешивается с bgonly."""
        man = [dict(id='n', cond='noise', lang='en', ref='')]
        S = score(man, {'n_noise': dict(text='x y')})
        self.assertEqual(S['noise'], [2, 1, 1])  # слов выдано, клипов, клипов с текстом
        self.assertNotIn('bgonly', S)

class TestMain(unittest.TestCase):
    def test_main_prints_wer_percent_and_writes_scores(self):
        """Охраняет: main() печатает WER = ошибки/слова эталона в процентах и пишет out/scores.json."""
        man = [dict(id='a', cond='clean', lang='en', ref='one two three four'),
               dict(id='b', cond='bgonly', lang='en', ref=''), dict(id='n', cond='noise', lang='en', ref='')]
        out = {'a_clean': dict(text='one too tree four'), 'b_bgonly': dict(text='hi there'), 'n_noise': dict(text='')}
        old = os.getcwd(); d = tempfile.mkdtemp(); os.makedirs(d + '/out')
        json.dump(man, open(d + '/manifest.json', 'w'))
        # Разные ответы у движков: подмена одного другим в main() должна стать видна.
        json.dump(out, open(f'{d}/out/ore.json', 'w'))
        worse = dict(out, a_clean=dict(text='x y z w'))
        json.dump(worse, open(f'{d}/out/whisper-small.json', 'w'))
        os.chdir(d); buf = io.StringIO()
        try:
            with contextlib.redirect_stdout(buf): S_mod.main()
            saved = json.load(open('out/scores.json'))
        finally:
            os.chdir(old)
        self.assertIn('WER 50.0%', buf.getvalue())
        self.assertEqual(saved['ore']['clean|all'], [2, 4, 1])
        self.assertEqual(saved['whisper-small']['clean|all'], [4, 4, 1])
        self.assertIn('bgonly     слов выдано 2 на 1 клипов; клипов с текстом 1', buf.getvalue())
        self.assertIn('noise      слов выдано 0 на 1 клипов; клипов с текстом 0', buf.getvalue())

if __name__ == '__main__':
    unittest.main()
