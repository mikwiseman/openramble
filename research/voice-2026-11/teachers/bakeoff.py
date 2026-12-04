#!/usr/bin/env python3
"""Run the GGUF candidates one after another: fetch, wait for memory, recognize, score.

    python3 bakeoff.py [name ...]      # all of MODELS in order, or only the named ones

One model at a time. Before each one the free memory must hold the model file
plus 2.5 GB; otherwise it waits up to 30 minutes and then moves the model to the
end of the queue once, and after that skips it. The next model's file downloads
while the current one runs. Log lines go to stdout.
"""
from __future__ import annotations

import subprocess
import sys
import threading
import time
from pathlib import Path

from common import HERE, TEACHERS, free_gb, swap_used_gb

HC = "handy-computer/"
LOCAL = None  # a file already on this Mac

# name, repo, commit, file, sets, backend, extra options
MODELS = [
    ("ultra-q4km-cpu", LOCAL, None, str(Path.home() / ".openramble/voice/train/shipped-link/parakeet-ultra-Q4_K_M.gguf"),
     "en,ru", "cpu", ""),
    ("whisper-large-v3", HC + "whisper-large-v3-gguf", "274ad1d1cf680b7ee53cc70f78461394cd3a344b",
     "whisper-large-v3-Q8_0.gguf", "en,ru,he", "auto", ""),
    ("qwen3-asr-1.7b", HC + "Qwen3-ASR-1.7B-gguf", "0e0a596e3959c3f3f2ab7d443a5b6f0f4a4bba6f",
     "Qwen3-ASR-1.7B-Q8_0.gguf", "en,ru", "auto", ""),
    ("gigaam-v3-rnnt", LOCAL, None, str(TEACHERS / "gigaam-v3-rnnt/gigaam-v3-rnnt-Q8_0.gguf"), "ru", "auto", ""),
    ("gigaam-v3-e2e-rnnt", LOCAL, None, str(TEACHERS / "gigaam-v3-e2e-rnnt/gigaam-v3-e2e-rnnt-Q8_0.gguf"), "ru",
     "auto", ""),
    ("canary-1b-v2", HC + "canary-1b-v2-gguf", "692af661b140183b60e44f55ad03c59e1e77d078",
     "canary-1b-v2-Q8_0.gguf", "en,ru", "auto", ""),
    ("cohere-transcribe", HC + "cohere-transcribe-03-2026-gguf", "7353b6040bdc1be9e5a3823d99d5fe12afe88264",
     "cohere-transcribe-03-2026-Q8_0.gguf", "en", "auto", ""),
    ("canary-qwen-2.5b", HC + "canary-qwen-2.5b-gguf", "a4480da236b7d99d7a12186868de021ef4ff5ced",
     "canary-qwen-2.5b-Q8_0.gguf", "en", "auto", ""),
    ("whisper-large-v3-turbo", HC + "whisper-large-v3-turbo-gguf", "18ada752005f5fddef499256f9a458d0b37a203a",
     "whisper-large-v3-turbo-Q8_0.gguf", "en,ru,he", "auto", ""),
    ("hebrew-parakeet", LOCAL, None,
     str(Path.home() / ".openramble/hebrew/model/parakeet-tdt-0.6b-v3-he-Q8_0.gguf"), "he", "auto", ""),
    # Granite Speech 4.1 2B (English only) was dropped and Voxtral moved from Q6_K to Q4_K_M to stay
    # inside 25 GB of traffic, after duplicate downloads left by queue restarts (see fetch.py).
    ("voxtral-mini-4b-realtime", HC + "Voxtral-Mini-4B-Realtime-2602-gguf", "7fd3d424fc558edca2c53808578b0541ef52a81a",
     "Voxtral-Mini-4B-Realtime-2602-Q4_K_M.gguf", "en,ru", "auto", ""),
    # Not run, for the 25 GB download budget once TheStage's 3.2 GB file was added: Voxtral Mini 3B
    # (English only here; Voxtral Mini 4B Realtime above covers the family in English and Russian).
    # TheStage's Whisper fine-tune, converted by thestage.sh with the fork's convert-whisper.py.
    ("thewhisper-large-v3-turbo", LOCAL, None,
     str(TEACHERS / "thewhisper-large-v3-turbo/thewhisper-large-v3-turbo-Q8_0.gguf"), "en", "auto", ""),
]

# The phone class: small models on the processor only.
PHONE = [
    ("phone-moonshine-streaming-small", HC + "moonshine-streaming-small-gguf", "e53f28b0cb90308390c852068b950a1aadd238b0",
     "moonshine-streaming-small-Q8_0.gguf", "en", "cpu", ""),
    ("phone-moonshine-streaming-medium", HC + "moonshine-streaming-medium-gguf",
     "56302cde2ae162d1357a833d91775bcd06e91e1b", "moonshine-streaming-medium-Q8_0.gguf", "en", "cpu", ""),
    ("phone-moonshine-base", HC + "moonshine-base-gguf", "124f8cf8d3c1c56ad0f6ebc44aaafc0622e62d97",
     "moonshine-base-Q8_0.gguf", "en", "cpu", ""),
    ("phone-whisper-base", HC + "whisper-base-gguf", "42fcd2077de47c36d779309e0e91b76ec620f56d",
     "whisper-base-Q8_0.gguf", "en,ru,he", "cpu", ""),
    ("phone-whisper-small", HC + "whisper-small-gguf", "4afdc7942ecf1997f359deae48a63506b062eac4",
     "whisper-small-Q8_0.gguf", "en,ru,he", "cpu", ""),
    ("phone-parakeet-tdt_ctc-110m", HC + "parakeet-tdt_ctc-110m-gguf", "1c3f0d5378fdd358905cc410a93ed9e64f52d170",
     "parakeet-tdt_ctc-110m-Q8_0.gguf", "en", "cpu", ""),
    ("phone-canary-180m-flash", HC + "canary-180m-flash-gguf", "8b01fc77ac169a0a05c5c0332bbfe54acf65c26f",
     "canary-180m-flash-Q8_0.gguf", "en", "cpu", ""),
    ("phone-nemotron-3.5-asr-streaming-0.6b", HC + "nemotron-3.5-asr-streaming-0.6b-gguf",
     "53ce288f69326b415aeef030cfcb02a08a8096dd", "nemotron-3.5-asr-streaming-0.6b-Q8_0.gguf", "en,ru", "cpu", ""),
    # Apple's SpeechTranscriber: the tool built from apple/main.swift. It covers English only on this
    # Mac (no Russian or Hebrew locale is supported), and it chooses its own hardware.
    ("phone-apple-speechtranscriber", LOCAL, None, str(TEACHERS / "apple/apple-transcribe"), "en", "apple", ""),
]

PY = sys.executable


def log(message: str) -> None:
    print(time.strftime("%H:%M:%S ") + message, flush=True)


def path_of(model) -> Path:
    name, repo, _, filename, *_ = model
    return Path(filename) if repo is LOCAL else TEACHERS / name / filename


def fetch(model) -> bool:
    name, repo, commit, filename, *_ = model
    if repo is LOCAL:
        return Path(filename).exists()
    done = subprocess.run([PY, str(HERE / "fetch.py"), repo, commit, filename, name], capture_output=True, text=True)
    log(f"fetch {name}: {(done.stdout or done.stderr).strip()[-300:]}")
    return done.returncode == 0


def wait_for_memory(need_gb: float, minutes: int = 30) -> bool:
    for _ in range(minutes * 2):
        free = free_gb()
        if free >= need_gb:
            log(f"memory: {free:.1f} GB free, need {need_gb:.1f}, swap used {swap_used_gb():.1f} GB")
            return True
        log(f"memory: {free:.1f} GB free, need {need_gb:.1f}; waiting")
        time.sleep(30)
    return False


def main() -> int:
    wanted = sys.argv[1:]
    queue = [m for m in MODELS + PHONE if not wanted or m[0] in wanted]
    postponed: set[str] = set()
    fetched: dict[str, threading.Thread] = {}
    ok: dict[str, bool] = {}

    def start_fetch(model):
        if model[0] not in fetched:
            thread = threading.Thread(target=lambda: ok.__setitem__(model[0], fetch(model)))
            thread.start()
            fetched[model[0]] = thread

    while queue:
        model = queue.pop(0)
        name, _, _, _, sets, backend, extra = model
        start_fetch(model)
        fetched[name].join()
        if queue:
            start_fetch(queue[0])
        if not ok.get(name):
            log(f"{name}: no model file, skipped")
            continue
        size_gb = path_of(model).stat().st_size / 1e9
        if not wait_for_memory(size_gb + 2.5):
            if name not in postponed:
                postponed.add(name)
                queue.append(model)
                log(f"{name}: postponed for memory")
            else:
                log(f"{name}: skipped for memory")
            continue
        log(f"{name}: run {sets} on {backend}")
        command = [PY, str(HERE / "run.py"), "--name", name, "--model", str(path_of(model)), "--sets", sets,
                   "--backend", backend]
        if backend == "auto":
            # Eight clips per call on the graphics chip: on 80 English clips Whisper large-v3 gave
            # the same text character for character as one clip at a time, 1.7 times faster.
            extra = (extra + " --batch-size 8").strip()
        if extra:
            command += ["--extra", extra]
        subprocess.run(command)
        subprocess.run(["uv", "run", "--quiet", "--with", "jiwer==4.0.0", "python", str(HERE / "tally.py"), name])
    for thread in fetched.values():
        thread.join()
    log("queue done")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
