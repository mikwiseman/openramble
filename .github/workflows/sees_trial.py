"""Fetches the voice model and the model for voices as their manifests name them, and cuts the talk. A trial, not merged."""
import hashlib, json, subprocess, sys
from pathlib import Path

film, models = Path(sys.argv[1]), Path(sys.argv[2])
film.mkdir(parents=True), models.mkdir(parents=True)
res = Path("Packages/LocalASR/Sources/LocalASR/Resources")
for name, folder in (("model-manifest.json", "voice"), ("diarization-model-manifest.json", "speakers")):
    told = json.loads((res / name).read_text())
    for file in told["files"]:
        out = models / folder / file["path"]
        out.parent.mkdir(parents=True, exist_ok=True)
        url = f"https://huggingface.co/{told['repository']}/resolve/{told['revision']}/{file['path']}"
        subprocess.run(["curl", "-fsSL", "--retry", "4", "-o", out, url], check=True)
        with open(out, "rb") as f:
            assert hashlib.file_digest(f, "sha256").hexdigest() == file["sha256"], file["path"]
talk = "https://video.fosdem.org/2021/L.lightningtalks/foss_for_historians.mp4"
another = "https://video.fosdem.org/2021/L.lightningtalks/chezmoi.mp4"
subprocess.run(["curl", "-fsSL", "--retry", "4", "-o", film / "talk.mp4", talk], check=True)

def run(*a): subprocess.run(["ffmpeg", "-nostdin", "-v", "error", "-y", *map(str, a)], check=True)
def sound(src, start, seconds, name):
    run("-ss", start, "-i", src, "-t", seconds, "-vn", "-ac", 1, "-ar", 16000, "-f", "f32le", film / name)
    return name

times = [(60.66, 64.5), (65.96, 70.46), (100.44, 105.26), (110.16, 114.2), (119.74, 124.04), (135.5, 139.26),
         (153.76, 157.54), (159.0, 163.3), (173.12, 177.14), (183.38, 187.52), (193.1, 197.78), (198.42, 202.02), (202.04, 205.7),
         (213.0, 216.62)]
def whisper(name, out):
    """Their throat replaced by noise, the mouth kept: linear prediction, 25 ms at a time."""
    import numpy as np
    x = np.fromfile(film / name, "<f4").astype(float)
    n, hop, order, window, rng = 400, 100, 18, np.hanning(400), np.random.default_rng(1)
    y, weight = np.zeros(len(x) + n), np.zeros(len(x) + n)
    x = np.append(x, np.zeros(n))
    for at in range(0, len(x) - n, hop):
        part = np.append(x[at], x[at + 1:at + n] - 0.95 * x[at:at + n - 1]) * window
        r = np.correlate(part, part, "full")[n - 1:n + order]
        if r[0] < 1e-9: continue
        rows = np.array([[r[abs(i - j)] for j in range(order)] for i in range(order)]) + np.eye(order) * r[0] * 1e-4
        a = np.linalg.solve(rows, r[1:order + 1])
        gain = np.sqrt(max(r[0] - a @ r[1:order + 1], 0) / (window ** 2).sum())
        noise, made = rng.standard_normal(n) * gain, np.zeros(n + order)
        for i in range(n): made[i + order] = noise[i] + a @ made[i:i + order][::-1]
        y[at:at + n] += made[order:] * window
        weight[at:at + n] += window ** 2
    y = (y / np.maximum(np.sqrt(weight), 1e-3))[:len(x) - n]
    y.astype("<f4").tofile(film / out)

takes = []
for n, (a, b) in enumerate(times):
    run("-ss", a, "-i", film / "talk.mp4", "-t", round(b - a, 2), "-an", "-vf", "fps=30", "-c:v", "libx264", "-preset", "veryfast",
        "-crf", 8, "-pix_fmt", "yuv420p", film / f"{n}.mp4")
    takes.append({"sound": sound(film / "talk.mp4", a, round(b - a, 2), f"{n}.f32"), "film": f"{n}.mp4"})
    whisper(f"{n}.f32", f"{n}.whisper")
plan = {"voice": sound(film / "talk.mp4", 340, 90, "voice.f32"), "other": sound(another, 60, 120, "other.f32"), "takes": takes}
(film / "sees.json").write_text(json.dumps(plan))
print(len(takes), "sentences")
