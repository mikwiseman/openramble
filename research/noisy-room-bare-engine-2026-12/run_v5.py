"""Voice v3 against Voice v5.1, with and without --owner-wav, on the set gen.py builds.

    python3 gen.py
    python3 run_v5.py

Environment: ORE_BIN (path to ore-cli), ORE_V3 and ORE_V5 (GGUF files), SPEAKER_WEIGHTS
(weight.bin). Writes out-v5/<label>.json ({clip: {text, sec}}) and audio/owner_<lang>.wav,
one extra sentence per target voice that is not part of the scored set. A failing ore-cli
run stops the script, so a crash is never counted as "0 words".
"""
import json
import os
import subprocess
import time
from pathlib import Path

from gen import tts

LABELS = ("ore-v3", "ore-v5", "ore-v5-owner")
OWNER = {
    "en": ("Samantha", "This is my own voice, and I am reading one ordinary sentence so the model can learn how I sound."),
    "ru": ("Milena", "Это мой собственный голос, и я читаю одно обычное предложение, чтобы модель запомнила, как я звучу."),
}


def command(label, clip, lang):
    model = os.environ["ORE_V3" if label == "ore-v3" else "ORE_V5"]
    cmd = [os.environ["ORE_BIN"], "run", model, clip, "4"]
    if label == "ore-v5-owner":
        cmd += ["--owner-wav", f"audio/owner_{lang}.wav", "--speaker-weights", os.environ["SPEAKER_WEIGHTS"]]
    return cmd


def main():
    for lang, (voice, text) in OWNER.items():
        tts(text, voice, f"audio/owner_{lang}.wav")
    manifest = json.loads(Path("manifest.json").read_text(encoding="utf-8"))
    Path("out-v5").mkdir(exist_ok=True)
    for label in LABELS:
        out = {}
        for c in manifest:
            key = f"{c['id']}_{c['cond']}"
            start = time.time()
            r = subprocess.run(command(label, f"audio/{key}.wav", c["lang"]), capture_output=True, text=True, check=True)
            out[key] = dict(text=r.stdout.strip(), sec=round(time.time() - start, 2))
        Path(f"out-v5/{label}.json").write_text(json.dumps(out, ensure_ascii=False, indent=1), encoding="utf-8")
        print(label, "done", len(out))


if __name__ == "__main__":
    main()
