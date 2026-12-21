"""Compose a near-field-gated variant from cached runs: use the variant's result only when the
clip's dynamic range (p99 / p10 of non-silent 20 ms frame energies) is at least D dB, else today's.
  python nearfield.py MANIFEST OUTDIR BASEVARIANT D"""
import json, sys
import numpy as np, soundfile as sf
sys.path.insert(0, __file__.rsplit('/', 1)[0])
import nearfar as NF
man, outdir, base, D = sys.argv[1], sys.argv[2], sys.argv[3], float(sys.argv[4])
rows = [json.loads(l) for l in open(man)]
today = {d['id']: d for d in map(json.loads, open(f'{outdir}/today.jsonl'))}
var = {d['id']: d for d in map(json.loads, open(f'{outdir}/{base}.jsonl'))}
on = 0
with open(f'{outdir}/nf{int(D)}-{base}.jsonl', 'w') as f:
    for r in rows:
        x, _ = sf.read(r['wav'], dtype='float32')
        e = NF.frames_energy(x); nz = e[e >= 1e-11]
        dr = 10 * np.log10(np.percentile(nz, 99) / np.percentile(nz, 10)) if len(nz) >= 20 else 0
        d = var[r['id']] if dr >= D else today[r['id']] | {'left': 0}
        on += dr >= D
        f.write(json.dumps(d, ensure_ascii=False) + '\n')
print(base, D, 'rule on in', on, 'of', len(rows))
