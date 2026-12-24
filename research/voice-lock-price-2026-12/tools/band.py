"""How much of a take lies between 5 and 7.5 kHz, in dB against 300 to 3400 Hz, over its louder half. A phone-quality call has next to nothing there."""
import numpy as np
def band(x, n=512):
    f = x[: len(x) // n * n].reshape(-1, n); e = (f ** 2).sum(1); f = f[e >= np.median(e)]
    p = (np.abs(np.fft.rfft(f * np.hanning(n), axis=1)) ** 2).sum(0); hz = np.fft.rfftfreq(n, 1 / 16000)
    return float(10 * np.log10((p[(hz >= 5000) & (hz <= 7500)].sum() + 1e-12) / (p[(hz >= 300) & (hz <= 3400)].sum() + 1e-12)))
