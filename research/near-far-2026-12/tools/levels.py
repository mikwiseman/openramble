"""Level statistics per set: the loudest phrase's absolute level, the floor, and the
level gap of every other phrase (dB under the loudest). No recognition, no text."""
import json, sys
import numpy as np, soundfile as sf
sys.path.insert(0, __file__.rsplit('/', 1)[0])
import nearfar as NF

def stats(manifest, by=None):
    rows = [json.loads(l) for l in open(manifest)]
    out = {}
    for r in rows:
        x, _ = sf.read(r['wav'], dtype='float32')
        seg, lev, floor = NF.phrases(x)
        if not seg: continue
        e = NF.frames_energy(x)
        m = int(np.argmax(lev)); a, b = seg[m]
        peak_dbfs = 10*np.log10(max(np.percentile(e[a:b+1], 80), 1e-12))
        floor_dbfs = 10*np.log10(max(floor, 1e-12))
        gaps = [max(lev) - v for i, v in enumerate(lev) if i != m]
        k = r.get(by, 'all') if by else 'all'
        d = out.setdefault(k, {'peak': [], 'floor': [], 'gaps': [], 'snr': []})
        d['peak'].append(peak_dbfs); d['floor'].append(floor_dbfs); d['gaps'] += gaps; d['snr'].append(peak_dbfs - floor_dbfs)
    for k, d in sorted(out.items()):
        p = lambda v: np.percentile(v, [10, 50, 90]).round(1).tolist() if len(v) else None
        g = np.array(d['gaps'])
        print(f"{k:22s} clips {len(d['peak']):4d} peak dBFS {p(d['peak'])} floor {p(d['floor'])} snr {p(d['snr'])} | other phrases {len(g)}: <6dB {np.mean(g<6):.2f} 6-10 {np.mean((g>=6)&(g<10)):.2f} 10-15 {np.mean((g>=10)&(g<15)):.2f} 15-20 {np.mean((g>=15)&(g<20)):.2f} >20 {np.mean(g>=20):.2f}")

stats(sys.argv[1], sys.argv[2] if len(sys.argv) > 2 else None)
