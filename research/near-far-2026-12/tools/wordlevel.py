"""Word-level variant from cached today's words: a word whose own level (loud frames over its
span, padded) sits more than T dB under the near reference (the loudest phrase) is left out.
Optional near-field gate D (dynamic range). Writes OUTDIR/wl<T>[-nf<D>].jsonl. No recognition.
  python wordlevel.py MANIFEST OUTDIR T [D] [RUN]   (RUN: consecutive low words needed, default 1)"""
import json, sys, os
import numpy as np, soundfile as sf
sys.path.insert(0, __file__.rsplit('/', 1)[0])
import nearfar as NF
man, outdir, T = sys.argv[1], sys.argv[2], float(sys.argv[3])
D = float(sys.argv[4]) if len(sys.argv) > 4 and sys.argv[4] != '-' else None
RUN = int(sys.argv[5]) if len(sys.argv) > 5 else 1
cache = {}
for l in open(f'{outdir}/_masked_cache.jsonl'):
    d = json.loads(l)
    if d['key'].endswith('|today'): cache[d['key'][:-6]] = d
rows = [json.loads(l) for l in open(man)]
name = f'wl{int(T)}' + (f'-nf{int(D)}' if D else '') + (f'-run{RUN}' if RUN > 1 else '')
n_on = 0
with open(f'{outdir}/{name}.jsonl', 'w') as f:
    for r in rows:
        c = cache[r['id']]; words = c['words']
        x, _ = sf.read(r['wav'], dtype='float32')
        e = NF.frames_energy(x)
        seg, lev, floor = NF.phrases(x)
        nz = e[e >= 1e-11]
        dr = 10 * np.log10(np.percentile(nz, 99) / np.percentile(nz, 10)) if len(nz) >= 20 else 0
        if not seg or not words or (D and dr < D):
            f.write(json.dumps({'id': r['id'], 'text': c['text'], 'left': 0, 'left_text': ''}, ensure_ascii=False) + '\n'); continue
        ref = max(lev)
        low = []
        for w, t0, t1 in words:
            a = max(0, int(t0 / 0.02) - 2); b = min(len(e), int(t1 / 0.02) + 3)
            v = 10 * np.log10(max(np.percentile(e[a:b], 80) - floor, 1e-12)) if b > a else -120
            low.append(v < ref - T)
        if RUN > 1:  # a low word is left out only inside a run of at least RUN low words
            keep_low = [False] * len(low); i = 0
            while i < len(low):
                if low[i]:
                    j = i
                    while j < len(low) and low[j]: j += 1
                    if j - i >= RUN:
                        for k in range(i, j): keep_low[k] = True
                    i = j
                else: i += 1
            low = keep_low
        n_on += any(low)
        kept = [w[0] for w, l in zip(words, low) if not l]; gone = [w[0] for w, l in zip(words, low) if l]
        f.write(json.dumps({'id': r['id'], 'text': ' '.join(kept), 'left': int(sum(low)), 'left_text': ' '.join(gone)}, ensure_ascii=False) + '\n')
print(name, 'changed', n_on, 'of', len(rows))
