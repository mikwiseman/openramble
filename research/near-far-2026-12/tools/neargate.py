"""Near-gate words variant from cached today's words. Frames whose smoothed level is within T dB
of the near reference (the loudest phrase's level) are near; near frames are widened by `pre`
and `hang` frames and gaps up to `gap` frames are filled. A word whose middle lies outside the
near regions is left out. Optional dynamic-range gate D. No recognition.
  python neargate.py MANIFEST OUTDIR T [D|-] [hang=15] [pre=5]"""
import json, sys
import numpy as np, soundfile as sf
sys.path.insert(0, __file__.rsplit('/', 1)[0])
import nearfar as NF
man, outdir, T = sys.argv[1], sys.argv[2], float(sys.argv[3])
D = float(sys.argv[4]) if len(sys.argv) > 4 and sys.argv[4] != '-' else None
hang = int(sys.argv[5]) if len(sys.argv) > 5 else 15
pre = int(sys.argv[6]) if len(sys.argv) > 6 else 5
cache = {}
for l in open(f'{outdir}/_masked_cache.jsonl'):
    d = json.loads(l)
    if d['key'].endswith('|today'): cache[d['key'][:-6]] = d
rows = [json.loads(l) for l in open(man)]
name = f'ng{int(T)}-h{hang}' + (f'-nf{int(D)}' if D else '')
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
        s = np.convolve(e, np.ones(5) / 5, 'same')
        lv = 10 * np.log10(np.maximum(s - floor, 1e-12))
        near = lv >= ref - T
        idx = np.flatnonzero(near)
        mask = np.zeros(len(e), bool)
        for i in idx: mask[max(0, i - pre): i + hang + 1] = True
        low = []
        for w, t0, t1 in words:
            m = int(((t0 + t1) / 2) / 0.02)
            low.append(not (0 <= m < len(mask) and mask[m]))
        n_on += any(low)
        kept = [w[0] for w, l in zip(words, low) if not l]; gone = [w[0] for w, l in zip(words, low) if l]
        f.write(json.dumps({'id': r['id'], 'text': ' '.join(kept), 'left': int(sum(low)), 'left_text': ' '.join(gone)}, ensure_ascii=False) + '\n')
print(name, 'changed', n_on, 'of', len(rows))
