import json, sys
import numpy as np, soundfile as sf
sys.path.insert(0, __file__.rsplit('/', 1)[0])
import nearfar as NF
rows = [json.loads(l) for l in open(sys.argv[1])]; by = sys.argv[2]
out = {}
for r in rows:
    x, _ = sf.read(r['wav'], dtype='float32')
    e = NF.frames_energy(x)
    zero = np.mean(e < 1e-11)
    nz = e[e >= 1e-11]
    if len(nz) < 20: continue
    floor = np.percentile(nz, 10); peak = np.percentile(nz, 99)
    d = out.setdefault(r.get(by), {'zero': [], 'snr': []})
    d['zero'].append(zero); d['snr'].append(10*np.log10(peak/floor))
for k, d in sorted(out.items()):
    print(f"{k:20s} zero-frame share p50 {np.median(d['zero']):.2f} clips with >5% zeros {np.mean(np.array(d['zero'])>0.05):.2f} | p99/p10 non-zero dB {np.percentile(d['snr'],[10,50,90]).round(1).tolist()}")
