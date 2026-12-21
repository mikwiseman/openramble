"""Which friend drops does the rule cause? A drop counts as caused when at least half of that
speaker's talk time lies inside left-out phrases. Also: level gap of those phrases. No text printed."""
import json, sys
import numpy as np, soundfile as sf
sys.path.insert(0, __file__.rsplit('/', 1)[0])
import nearfar as NF, score as SC
man, outdir, var, thr = sys.argv[1], sys.argv[2], sys.argv[3], float(sys.argv[4])
rows = [json.loads(l) for l in open(man)]
today = {d['id']: d for d in map(json.loads, open(f'{outdir}/today.jsonl'))}
vr = {d['id']: d for d in map(json.loads, open(f'{outdir}/{var}.jsonl'))}
caused = other = 0; gaps = []; durs = []
for r in rows:
    if vr[r['id']].get('left', 0) == 0: continue
    x, _ = sf.read(r['wav'], dtype='float32')
    seg, lev, _ = NF.phrases(x); left = NF.decide(seg, lev, thr)
    rng = [(a*0.02, (b+1)*0.02, max(lev)-v, (b-a+1)*0.02) for (a, b), v, l in zip(seg, lev, left) if l]
    a = SC.clip_stats(r, today[r['id']]['text']); b = SC.clip_stats(r, vr[r['id']]['text'])
    for s, (ka, n) in a['spk'].items():
        kb = b['spk'][s][0]
        if n >= 4 and ka >= 0.3 * n and kb < 0.5 * ka:
            tot = sum(g['t1'] - g['t0'] for g in r['segments'] if g['speaker'] == s)
            inside = sum(max(0, min(g['t1'], q1) - max(g['t0'], q0)) for g in r['segments'] if g['speaker'] == s for q0, q1, _, _ in rng)
            if tot > 0 and inside / tot >= float(__import__("os").environ.get("FRAC", "0.5")):
                caused += 1
                gaps += [gp for q0, q1, gp, d in rng if any(min(g['t1'], q1) > max(g['t0'], q0) for g in r['segments'] if g['speaker'] == s)]
                durs += [d for q0, q1, gp, d in rng if any(min(g['t1'], q1) > max(g['t0'], q0) for g in r['segments'] if g['speaker'] == s)]
            else:
                other += 1
print(var, 'drops caused by left-out phrases', caused, 'other', other,
      'gap dB p10/50/90', np.percentile(gaps, [10, 50, 90]).round(1).tolist() if gaps else None,
      'phrase s p10/50/90', np.percentile(durs, [10, 50, 90]).round(2).tolist() if durs else None)
