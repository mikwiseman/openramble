"""Счёт бенчмарка OpenRamble: WER по условиям и число выданных слов там, где цель молчит.
Вход: manifest.json (эталоны) и out/<engine>.json (ответы). Выход: печать и out/scores.json.
Чего не делает: не запускает движки и не сравнивает с цифрами авторов. updated: 2026-12-16"""
import json, re, collections

# Условия, где диктующий молчит: считаем выданные слова, а не WER (одно место для score() и main()).
SILENT = ('bgonly', 'noise')

def norm(s):
    """Строка -> список слов: нижний регистр, ё=е, без пунктуации."""
    return re.findall(r"[^\W_]+(?:'[^\W_]+)*", s.lower().replace('ё', 'е'))

def ed(a, b):
    """Расстояние Левенштейна между списками слов (замена/вставка/удаление = 1)."""
    d = list(range(len(b) + 1))
    for i, x in enumerate(a, 1):
        p, d[0] = d[0], i
        for j, y in enumerate(b, 1):
            p, d[j] = d[j], min(d[j] + 1, d[j - 1] + 1, p + (x != y))
    return d[len(b)]

def score(man, out):
    """Считает счётчики по условиям. Для речевых условий [ошибки, слов эталона, клипов],
    для bgonly/noise [слов выдано, клипов, клипов с текстом]. Возвращает dict."""
    # Счётчик по ключу условия; тройка полей значит разное для речи и для молчащей цели (см. docstring).
    S = collections.defaultdict(lambda: [0, 0, 0])
    for c in man:
        k = f"{c['id']}_{c['cond']}"
        hyp = norm(out[k]['text']); ref = norm(c['ref']); cond = c['cond']
        # Цель молчит: эталона нет, поэтому считаем выданные слова, а не WER (деление на ноль исключено).
        if cond in SILENT:
            s = S[cond]; s[0] += len(hyp); s[1] += 1; s[2] += (len(hyp) > 0)
        else:
            # Каждый клип идёт в два ведра: свой язык и общее, чтобы получить и разрез, и итог.
            for key in (f"{cond}|{c['lang']}", f"{cond}|all"):
                s = S[key]; s[0] += ed(ref, hyp); s[1] += len(ref); s[2] += 1
    return dict(S)

def main():
    """Читает manifest.json и out/*.json, печатает таблицу WER и пишет out/scores.json."""
    # Движки фиксированы: ore (OpenRamble Voice v3) и whisper-small; новый движок добавляется сюда.
    man = json.load(open('manifest.json', encoding='utf-8')); res = {}
    for eng in ['ore', 'whisper-small']:
        S = score(man, json.load(open(f'out/{eng}.json', encoding='utf-8'))); res[eng] = S
        print(eng)
        for k in sorted(S):
            v = S[k]
            if k in SILENT:
                print(f'  {k:10s} слов выдано {v[0]} на {v[1]} клипов; клипов с текстом {v[2]}')
            else:
                print(f'  {k:12s} WER {100*v[0]/max(v[1], 1):.1f}%  ({v[0]} ошибок / {v[1]} слов, {v[2]} клипов)')
    json.dump(res, open('out/scores.json', 'w', encoding='utf-8'), indent=1)

if __name__ == '__main__':
    main()
