"""Does the owner sample matter on the English clips? Run after run_v5.py.

    python3 control_v5.py

Same environment as run_v5.py (ORE_BIN, ORE_V5, SPEAKER_WEIGHTS). Counts the words v5.1
writes for the ten clean and the ten bystander-only English clips with three samples:
the 5 s one, a longer one of the same voice (separate text, not in the scored set), and
a sample of a different voice.
"""
import os
import subprocess

from gen import tts
from score_v5 import words

LONG = ("Every morning I walk down to the river before work and watch the boats leave the harbour. "
        "On quiet days I can hear the gulls, the bakery van and somebody practising the piano upstairs.")


def main():
    tts(LONG, "Samantha", "audio/control_long.wav")
    samples = (("owner, 5 s", "audio/owner_en.wav"),
               ("owner, long", "audio/control_long.wav"),
               ("other voice", "audio/owner_ru.wav"))
    for name, sample in samples:
        for cond in ("clean", "bgonly"):
            total = 0
            for i in range(10):
                cmd = [os.environ["ORE_BIN"], "run", os.environ["ORE_V5"], f"audio/en0{i}_{cond}.wav", "4",
                       "--owner-wav", sample, "--speaker-weights", os.environ["SPEAKER_WEIGHTS"]]
                total += len(words(subprocess.run(cmd, capture_output=True, text=True, check=True).stdout))
            print(f"{name:12s} {cond:7s} {total} words")


if __name__ == "__main__":
    main()
