"""Finds the face in a film, cuts out the lips for the lip reader, and says how well this mouth fits this sound."""
import sys
from pathlib import Path

import cv2
import numpy as np

REFERENCE = [[102.074, 94.272], [156.361, 93.578], [129.004, 135.903], [129.313, 157.823]]
FPS = 25


def pictures(film, times=None, start=0.0, seconds=None, height=480):
    """The film as 25 pictures a second on the sound's own clock. times: when each picture was taken, start: when the sound began."""
    v, F = cv2.VideoCapture(str(film)), []
    while True:
        ok, p = v.read()
        if not ok: break
        h, w = p.shape[:2]
        F.append(p if h <= height else cv2.resize(p, (round(w * height / h / 2) * 2, height), interpolation=cv2.INTER_AREA))
    if not F: sys.exit(f"{film} can't be read.")
    if times is None:
        times = np.arange(len(F)) / (v.get(cv2.CAP_PROP_FPS) or 30)
    at = np.asarray(times[: len(F)], float) - start
    n = int((seconds if seconds else at[-1]) * FPS)
    k = np.arange(n) / FPS
    near = np.clip(np.searchsorted((at[1:] + at[:-1]) / 2, k), 0, len(at) - 1)
    return [F[i] for i in near], float(np.max(np.diff(at))) if len(at) > 1 else 0.0


def track(F, home):
    """478 points of the face for every picture, or None."""
    from flface import FaceTracker
    t = FaceTracker(Path(home) / "face_landmarker.task")
    L = [t.detect(p, i * 1000 // FPS) for i, p in enumerate(F)]
    t.close()
    return L


def cuts(F, L):
    """What the lip reader wants to see: lips and face, 96 by 96, turned upright. None without a face."""
    from flanchors import anchors, interpolate
    from flcrops import CropParams, face_crops, lip_crops
    how = CropParams.from_dict(dict(size=96, lip_reference=REFERENCE, face_reference=REFERENCE, reference_canvas=256, face_canvas=256, smoothing_window=12))
    A = interpolate([None if l is None else anchors(l) for l in L])
    if A is None: return None
    G = [cv2.cvtColor(p, cv2.COLOR_BGR2GRAY) for p in F]
    return lip_crops(G, A, how), face_crops(G, A, how)


def opening(L):
    """How far the lips are apart, as a share of the face's height."""
    return np.array([np.nan if l is None else np.linalg.norm(l[13] - l[14]) / np.linalg.norm(l[10] - l[152]) for l in L])


def box(F, L):
    """The cut the matcher was taught on: a square around the face and a bit below, 112 by 112."""
    from scipy.signal import medfilt
    ok = [i for i, l in enumerate(L) if l is not None]
    if len(ok) < 3: return None
    b = np.array([[*L[i].min(0), *L[i].max(0)] for i in ok])
    b = np.stack([np.interp(np.arange(len(F)), ok, b[:, k]) for k in range(4)], 1)
    calm = (lambda z: medfilt(z, 13)) if len(F) >= 13 else (lambda z: z)
    s, y, x = calm(np.maximum(b[:, 2] - b[:, 0], b[:, 3] - b[:, 1]) / 2), calm((b[:, 1] + b[:, 3]) / 2), calm((b[:, 0] + b[:, 2]) / 2)
    s = np.where(s < 4, np.median(s), s)
    out = []
    for i, p in enumerate(F):
        g, c = cv2.cvtColor(p, cv2.COLOR_BGR2GRAY), int(s[i] * 1.8) + 1
        g = np.pad(g, c, constant_values=110)
        X, Y = x[i] + c, y[i] + c
        q = g[int(Y - s[i]) : int(Y + s[i] * 1.8), int(X - s[i] * 1.4) : int(X + s[i] * 1.4)]
        out.append(cv2.resize(q, (224, 224))[56:168, 56:168])
    return np.stack(out)


class Matcher:
    """LR-ASD or Light-ASD: does this mouth make this sound? Above zero: yes."""

    def __init__(self, home, repo):
        import torch
        for k in [k for k in sys.modules if k == "model" or k.startswith("model.")]: del sys.modules[k]
        sys.path.insert(0, str(Path(home) / repo))
        from model.Model import ASD_Model
        sys.path.pop(0)
        torch.set_grad_enabled(False)
        saved = {k.replace("module.", ""): v for k, v in torch.load(Path(home) / repo / "weight/finetuning_TalkSet.model", map_location="cpu", weights_only=True).items()}
        self.torch, self.net = torch, ASD_Model()
        self.net.load_state_dict({k[6:]: v for k, v in saved.items() if k.startswith("model.")})
        self.net.eval()
        last = {k.split("lossAV.FC.")[1]: v for k, v in saved.items() if "lossAV.FC." in k}
        self.last = torch.nn.Linear(last["weight"].shape[1], 2)
        self.last.load_state_dict(last)

    def __call__(self, x, V):
        """x: sound at 16 kHz, V: the cuts. One number for each picture."""
        return self.slid(x, V, [0])[0]

    def slid(self, x, V, moves):
        """The same with the sound moved to later by so many pictures, for each of the moves."""
        from python_speech_features import mfcc
        t = self.torch
        A = mfcc(np.asarray(x, np.float64) * 32768, 16000, numcep=13, winlen=0.025, winstep=0.010)
        n = min(len(A) // 4, len(V))
        total, times = np.zeros((len(moves), n)), np.zeros(n)
        for seconds in (2, 5):
            for i in range(0, n, seconds * FPS):
                j = min(n, i + seconds * FPS)
                if j - i < 5: continue
                eye = self.net.forward_visual_frontend(t.from_numpy(V[i:j].astype(np.float32))[None])
                for k, move in enumerate(moves):
                    a = np.roll(A, move * 4, 0)[i * 4 : j * 4]
                    e = self.net.forward_audio_visual_backend(self.net.forward_audio_frontend(t.from_numpy(a.astype(np.float32))[None]), eye)
                    total[k, i:j] += self.last(e.reshape(-1, e.shape[-1]))[:, 1].numpy()[: j - i]
                times[i:j] += 1
        return total / np.maximum(times, 1)
