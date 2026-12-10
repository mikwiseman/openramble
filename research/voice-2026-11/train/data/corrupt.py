"""Corruptions applied while loading: room echo, a second quieter voice, a crowd of far talkers,
noise, a narrow band, clipping and a level change, in that order (the order of a room, a
microphone and a gain).

Every random choice is made by `plan()` in the loader's main process from its seeded
generator and written into a recipe; `apply()` only carries the recipe out. So a batch is
the same whichever worker builds it, and a run that resumes builds the same batches.
Synthetic noise and rooms are drawn from a seed stored in the recipe.

Levels and signal-to-noise ratios are whole-clip RMS, as in boards/noise_conditions.py.
Noise, a second voice and the crowd are set relative to the speech after room echo.

The crowd (`crowd`, off by default) is what boards/crowd_conditions.py tests. One to eight other
clips, each through its own room with a weak direct path and at its own level, each starting at
the start of the item or at a random time and stopping at its end or at a random time. Their sum
sits 0 to 20 dB under the speaker, measured where a talker is on. A talker is a clip of the mix
in the speaker's language or in another, or a clip of the far pool (`voice_dir`,
`voice_manifest`). With probability `crowd_extend` the item grows by up to 5 s before the speaker
and up to 5 s after, and one talker runs through all of it; the label stays the speaker's words.
An empty item (loader.json `empty`) is the same scene with the speaker left out.

    recipe = plan(rng, Settings(), noise_files=[], rir_files=[], voice={"audio": ..., "offset": ..., "duration": ...})
    noisy, report = apply(clean, recipe)
    quiet = teacher(clean, recipe)        # what a clean teacher hears: silence where the recipe adds time
"""
from __future__ import annotations

import glob
from dataclasses import dataclass, fields
from pathlib import Path

import numpy as np
from scipy.signal import butter, fftconvolve, sosfilt

from .audio import RATE, gain_for, read_clip, rms

AUDIO_SUFFIXES = {".wav", ".flac", ".ogg", ".mp3"}


@dataclass
class Settings:
    """Probability of each corruption, and the range its strength is drawn from (uniformly)."""
    room: float = 0.3
    room_rt60: tuple = (0.2, 1.0)         # seconds for the echo to fall 60 dB (simulated rooms)
    room_drr: tuple = (-5.0, 10.0)        # direct sound over the echo, dB (simulated rooms)
    voice: float = 0.15
    voice_snr: tuple = (5.0, 20.0)        # the speech over a second voice, dB
    noise: float = 0.5
    noise_snr: tuple = (0.0, 30.0)        # the speech over the noise, dB
    band: float = 0.15
    band_low: tuple = (200.0, 500.0)      # Hz
    band_high: tuple = (2800.0, 4000.0)   # Hz
    clip: float = 0.05
    clip_fraction: tuple = (0.001, 0.03)  # share of samples driven past full scale
    level: float = 0.8
    level_db: tuple = (-50.0, -15.0)      # RMS dBFS of the result, never louder than full scale allows
    noise_dir: str | None = None          # real noise (MUSAN on the server); synthetic noise without it
    rir_dir: str | None = None            # real room responses (OpenSLR 26/28); simulated rooms without it
    crowd: float = 0.0                    # far talkers behind the speaker; `voice` above is the old single near voice
    crowd_talkers: tuple = (1, 8)         # how many, every count as likely as another
    crowd_snr: tuple = (0.0, 20.0)        # the speech over the sum of the talkers, dB: the lower of two draws,
                                          # so three quarters of the clips fall in the lower half of the range
    crowd_level: tuple = (-3.0, 3.0)      # each talker's own level beside the others, dB, as in the crowd test
    crowd_drr: tuple = (-30.0, -5.0)      # a far talker's direct sound over its echo, dB
    crowd_pool: float = 0.3               # share of talkers taken from the far pool, when one is given
    crowd_extend: float = 0.3             # probability that background runs before the speaker and after
    crowd_seconds: tuple = (0.0, 5.0)     # how long before, and how long after, each drawn on its own
    empty_crowd_talkers: tuple | None = None  # optional talker count range for empty items (e.g. (3, 8) so solo speech isn't muted)
    empty_crowd_drr: tuple | None = None      # optional stricter far-field DRR range for empty items (e.g. (-30.0, -10.0))
    empty_band: bool = True                   # whether telephone bandpass can be applied to empty items
    voice_dir: str | None = None          # the far pool as a folder of audio (MUSAN speech on the server)
    voice_manifest: str | tuple | None = None   # the far pool as manifests (the AMI far microphone): a file,
                                          # a folder, a pattern such as .../ami-sdm*, or a list of them

    @classmethod
    def from_dict(cls, values: dict | None) -> "Settings":
        values = dict(values or {})
        known = {f.name for f in fields(cls)}
        unknown = set(values) - known
        if unknown:
            raise ValueError(f"unknown corruption settings: {sorted(unknown)}")
        for name, value in values.items():
            if isinstance(value, list):
                values[name] = tuple(value)
        return cls(**values)

    def off(self) -> "Settings":
        return Settings(room=0, voice=0, noise=0, band=0, clip=0, level=0)


def audio_files(folder: str | None) -> list[str]:
    if not folder:
        return []
    files = sorted(str(p) for p in Path(folder).rglob("*") if p.suffix.lower() in AUDIO_SUFFIXES)
    if not files:
        raise FileNotFoundError(f"no audio files in {folder}")
    return files


@dataclass
class Scene:
    """What the crowd needs to know about one item: how long its speech is, how far the item may
    grow, the speaker's languages, the other clips of the mix near it, and the far pool."""
    samples: int
    spare: int = 0
    languages: frozenset = frozenset()
    near: list = None        # manifest rows: audio, offset, duration, language
    pool: list = None        # {"audio", "offset", "duration"}


def voice_pool(settings: Settings) -> list[dict]:
    """The far pool: every file of voice_dir whole, and every row of voice_manifest. A manifest row
    marked use=test stops the loader, as it does for training rows."""
    from .audio import seconds_of
    from .manifest import manifest_files, read_rows, refuse_test

    pool = [{"audio": path, "offset": 0.0, "duration": seconds_of(path)} for path in audio_files(settings.voice_dir)]
    manifests = settings.voice_manifest or ()
    for pattern in [manifests] if isinstance(manifests, str) else manifests:
        matches = sorted(glob.glob(str(pattern)))
        if not matches:
            raise FileNotFoundError(f"voice_manifest {pattern}: nothing there")
        for path in (path for match in matches for path in manifest_files(Path(match))):
            pool += [{"audio": row["audio"], "offset": row["offset"], "duration": row["duration"]}
                     for row in (refuse_test(r, str(path)) for r in read_rows(path))]
    return pool


def plan_crowd(rng: np.random.Generator, settings: Settings, rir_files: list[str], scene: Scene,
               empty: bool = False) -> dict | None:
    """The talkers behind one item, or None when no other clip is at hand."""
    near, pool = scene.near or [], scene.pool or []
    same = [row for row in near if row["language"] in scene.languages]
    other = [row for row in near if row["language"] not in scene.languages]
    if not (same or other or pool):
        return None
    talker_bounds = (settings.empty_crowd_talkers if (empty and settings.empty_crowd_talkers)
                     else settings.crowd_talkers)
    drr_bounds = (settings.empty_crowd_drr if (empty and settings.empty_crowd_drr)
                  else settings.crowd_drr)
    count = int(rng.integers(talker_bounds[0], talker_bounds[1] + 1))
    lead = trail = 0
    if scene.spare > 0 and rng.random() < settings.crowd_extend:
        lead, trail = (int(rng.uniform(*settings.crowd_seconds) * RATE) for _ in range(2))
        if lead + trail > scene.spare:                       # the item's length limit comes first
            lead, trail = (int(n * scene.spare / (lead + trail)) for n in (lead, trail))
    total = lead + scene.samples + trail
    shortest = min(total, RATE // 2)
    groups = {"same": same, "other": other, "pool": pool}
    talkers, taken = [], set()
    for index in range(count):
        if pool and (not (same or other) or rng.random() < settings.crowd_pool):
            name = "pool"
        else:
            name = "other" if rng.random() < 0.5 else "same"
            name = name if groups[name] else "same" if same else "other"
        group = groups[name]
        pick = int(rng.integers(len(group)))
        pick = next(((pick + step) % len(group) for step in range(len(group))
                     if (name, (pick + step) % len(group)) not in taken), pick)   # a clip not yet behind this item
        taken.add((name, pick))
        source = group[pick]
        start = 0 if rng.random() < 0.5 else int(rng.integers(total))
        stop = total if rng.random() < 0.5 else int(rng.integers(start, total)) + 1
        if index == 0 and (lead or trail):                   # background all through the added stretches
            start, stop = 0, total
        stop = min(total, max(stop, start + shortest))
        start = min(start, stop - shortest)
        seconds = (stop - start) / RATE
        # A clip longer than its stretch gives a window of it. When a clip is
        # shorter, chain distinct clips from the same group rather than looping
        # the same utterance: looping taught FastConformer self-attention to
        # treat any repeated human phrase as empty background chatter.
        window = source["duration"] > seconds
        skip = float(rng.uniform(0.0, source["duration"] - seconds)) if window else 0.0
        pieces = None
        if not window and len(group) > 1:
            pieces = [{"audio": source["audio"], "offset": source["offset"], "duration": source["duration"]}]
            covered = source["duration"]
            used_local = {pick}
            cursor = (pick + 1) % len(group)
            for _ in range(len(group) - 1):
                if covered >= seconds:
                    break
                if cursor not in used_local:
                    nxt = group[cursor]
                    pieces.append({"audio": nxt["audio"], "offset": nxt["offset"], "duration": nxt["duration"]})
                    covered += nxt["duration"]
                    used_local.add(cursor)
                cursor = (cursor + 1) % len(group)
        room = ({"file": rir_files[int(rng.integers(len(rir_files)))]} if rir_files
                else {"rt60": float(rng.uniform(*settings.room_rt60)), "seed": int(rng.integers(2**62))})
        room["drr"] = float(rng.uniform(*drr_bounds))
        entry = {"audio": source["audio"], "offset": source["offset"] + skip,
                 "duration": seconds if window else source["duration"], "phase": 0.0 if (window or pieces) else float(rng.random()),
                 "at": start, "samples": stop - start, "db": float(rng.uniform(*settings.crowd_level)),
                 "room": room, "from": name}
        if pieces:
            entry["pieces"] = pieces
        talkers.append(entry)
    low, high = settings.crowd_snr
    return {"snr": low + (high - low) * float(min(rng.random(), rng.random())), "lead": lead, "trail": trail, "talkers": talkers}


def plan(rng: np.random.Generator, settings: Settings, noise_files: list[str], rir_files: list[str],
         voice: dict | None, scene: Scene | None = None, empty: bool = False) -> dict:
    """The corruptions for one clip. `voice` is another clip (audio, offset, duration) that a
    second voice may be taken from; None leaves the second voice out. `scene` is what the crowd
    needs; None leaves the crowd out. `empty` plans an item without its speaker: far talkers,
    place noise or both, at the levels they would have behind the speaker."""
    def draw(bounds):
        return float(rng.uniform(*bounds))

    def seed():
        return int(rng.integers(2**62))

    def noise():
        entry = ({"file": noise_files[int(rng.integers(len(noise_files)))], "start": float(rng.random())}
                 if noise_files else {"kind": ("white", "pink", "brown")[int(rng.integers(3))], "seed": seed()})
        entry["snr"] = draw(settings.noise_snr)
        return entry

    recipe = {}
    if empty:
        recipe["mute"] = True
        holds = ("crowd", "noise", "both")[int(rng.integers(3))]
        crowd = plan_crowd(rng, settings, rir_files, scene, empty=True) if holds != "noise" and scene is not None else None
        if crowd:
            recipe["crowd"] = crowd
        if holds != "crowd" or not crowd:
            recipe["noise"] = noise()
    else:
        if rng.random() < settings.room:
            recipe["room"] = ({"file": rir_files[int(rng.integers(len(rir_files)))]} if rir_files
                              else {"rt60": draw(settings.room_rt60), "drr": draw(settings.room_drr), "seed": seed()})
        if voice is not None and rng.random() < settings.voice:
            recipe["voice"] = {"audio": voice["audio"], "offset": voice["offset"], "duration": voice["duration"],
                               "start": float(rng.random()), "snr": draw(settings.voice_snr)}
        # No draw is spent on the crowd when it is off, so the old mix keeps its batches.
        if settings.crowd > 0 and scene is not None and rng.random() < settings.crowd:
            crowd = plan_crowd(rng, settings, rir_files, scene)
            if crowd:
                recipe["crowd"] = crowd
        if rng.random() < settings.noise:
            recipe["noise"] = noise()
    if (not empty or settings.empty_band) and rng.random() < settings.band:
        recipe["band"] = {"low": draw(settings.band_low), "high": draw(settings.band_high)}
    if rng.random() < settings.clip:
        recipe["clip"] = {"fraction": draw(settings.clip_fraction)}
    if rng.random() < settings.level:
        recipe["level"] = {"db": draw(settings.level_db)}
    return recipe


# ----- the pieces -----

def synthetic_noise(kind: str, samples: int, seed: int) -> np.ndarray:
    white = np.random.default_rng(seed).standard_normal(samples)
    if kind == "white":
        return white.astype(np.float32)
    spectrum = np.fft.rfft(white)
    frequency = np.fft.rfftfreq(samples, 1.0 / RATE)
    frequency[0] = frequency[1] if samples > 1 else 1.0
    spectrum /= np.sqrt(frequency) if kind == "pink" else frequency      # pink 1/f, brown 1/f^2 in power
    return np.fft.irfft(spectrum, samples).astype(np.float32)


def looped(wave: np.ndarray, samples: int, start_fraction: float) -> np.ndarray:
    """`samples` samples of `wave` from a point `start_fraction` into it, repeated when short."""
    if len(wave) == 0:
        return np.zeros(samples, dtype=np.float32)
    return np.resize(np.roll(wave, -int(start_fraction * len(wave))), samples).astype(np.float32)


def simulated_room(rt60: float, drr_db: float, seed: int) -> np.ndarray:
    """Direct sound of 1 at time 0, then a tail of noise falling 60 dB in rt60 seconds whose
    energy is drr_db below the direct sound's."""
    length = max(2, int(rt60 * RATE))
    tail = np.random.default_rng(seed).standard_normal(length - 1) * 10.0 ** (-3.0 * np.arange(1, length) / length)
    tail *= np.sqrt(10.0 ** (-drr_db / 10.0) / np.sum(tail ** 2))
    return np.concatenate([[1.0], tail]).astype(np.float32)


def file_room(path: str) -> np.ndarray:
    """A measured or simulated response from a file, starting at its direct sound (its peak),
    so echo does not shift the speech in time."""
    response = read_clip(path)
    peak = int(np.argmax(np.abs(response)))
    response = response[peak:]
    return (response / response[0]).astype(np.float32)


DIRECT = 40      # samples of a response from its peak that count as the direct sound: 2.5 ms
FADE = 160       # samples over which a talker fades in and out: 10 ms


def far_room(room: dict) -> np.ndarray:
    """A room for a talker across it: the direct sound at most room["drr"] dB over the echo. A
    simulated room is made that way. A response from a file has its direct sound turned down to
    that, and is left alone when it is weaker already."""
    if "file" not in room:
        return simulated_room(room["rt60"], room["drr"], room["seed"])
    response = file_room(room["file"]).astype(np.float64)
    direct, echo = float(np.sum(response[:DIRECT] ** 2)), float(np.sum(response[DIRECT:] ** 2))
    if echo > 0 and direct > echo * 10.0 ** (room["drr"] / 10.0):
        response[:DIRECT] *= np.sqrt(echo * 10.0 ** (room["drr"] / 10.0) / direct)
    return response.astype(np.float32)


def crowd_sum(crowd: dict, samples: int) -> tuple[np.ndarray, np.ndarray, list[float]]:
    """The talkers of a crowd recipe over an item of `samples` samples, each at its own level
    beside the others: (their sum, where a talker is on, each talker's RMS while it is on)."""
    total = np.zeros(samples, dtype=np.float64)
    on = np.zeros(samples, dtype=bool)
    levels = []
    for talker in crowd["talkers"]:
        at, count = talker["at"], talker["samples"]
        if talker.get("pieces"):
            chunks = [read_clip(p["audio"], p["offset"], int(round(p["duration"] * RATE))) for p in talker["pieces"]]
            joined = np.concatenate(chunks) if chunks else np.zeros(0, dtype=np.float32)
            wave = joined[:count] if len(joined) >= count else looped(joined, count, talker["phase"])
        else:
            wave = looped(read_clip(talker["audio"], talker["offset"], int(round(talker["duration"] * RATE))), count, talker["phase"])
        wave = fftconvolve(wave, far_room(talker["room"]))[:count]
        fade = min(FADE, count // 2)
        if fade:
            ramp = 0.5 - 0.5 * np.cos(np.pi * (np.arange(fade) + 0.5) / fade)
            wave[:fade] *= ramp
            wave[count - fade:] *= ramp[::-1]
        level = rms(wave)
        if level < 1e-8:                         # a silent stretch of a clip: no talker
            levels.append(0.0)
            continue
        gain = 10.0 ** (talker["db"] / 20.0) / level
        total[at : at + count] += wave * gain
        on[at : at + count] = True
        levels.append(level * gain)
    return total, on, levels


def teacher(clean: np.ndarray, recipe: dict) -> np.ndarray:
    """What a clean teacher hears for this recipe: the clean clip, with silence for the stretches
    the crowd adds before and after the speaker, and silence all through when the speaker is left out."""
    crowd = recipe.get("crowd") or {}
    lead, trail = crowd.get("lead", 0), crowd.get("trail", 0)
    if recipe.get("mute"):
        return np.zeros(lead + len(clean) + trail, dtype=np.float32)
    if not (lead or trail):
        return clean
    return np.concatenate([np.zeros(lead, np.float32), clean.astype(np.float32, copy=False), np.zeros(trail, np.float32)])


def scaled_under(speech: np.ndarray, other: np.ndarray, snr_db: float) -> np.ndarray:
    """`other` scaled so the speech is snr_db above it (whole-clip RMS)."""
    return (other * (rms(speech) / (rms(other) + 1e-10) / 10.0 ** (snr_db / 20.0))).astype(np.float32)


def apply(clean: np.ndarray, recipe: dict) -> tuple[np.ndarray, dict]:
    """Carry out a recipe. Returns the corrupted clip and what was measured on the way."""
    x = clean.astype(np.float32, copy=True)
    report = {}
    silent = rms(x) < 1e-6
    if "room" in recipe:
        room = recipe["room"]
        response = file_room(room["file"]) if "file" in room else simulated_room(room["rt60"], room["drr"], room["seed"])
        x = fftconvolve(x, response)[: len(x)].astype(np.float32)
    speech = x
    crowd = recipe.get("crowd")
    if crowd or recipe.get("mute"):
        # The item as it will be: silence before and after the speech, and no speech at all in an empty item.
        lead, trail = (crowd["lead"], crowd["trail"]) if crowd else (0, 0)
        x = np.zeros(lead + len(speech) + trail, dtype=np.float32)
        if not recipe.get("mute"):
            x[lead : lead + len(speech)] = speech
    if "voice" in recipe and not silent:
        voice = recipe["voice"]
        other = read_clip(voice["audio"], voice["offset"], int(round(voice["duration"] * RATE)))
        other = scaled_under(speech, looped(other, len(x), voice["start"]), voice["snr"])
        x = x + other
        report["voice_snr"] = 20.0 * np.log10(rms(speech) / (rms(other) + 1e-10))
    if crowd and not silent:
        total, on, levels = crowd_sum(crowd, len(x))
        if on.any():
            # The level is measured where a talker is on, so a short remark is not louder than a long one.
            behind = float(np.sqrt(np.sum(total ** 2) / np.count_nonzero(on)))
            gain = rms(speech) / (behind + 1e-10) / 10.0 ** (crowd["snr"] / 20.0)
            x = x + (total * gain).astype(np.float32)
            report["crowd_snr"] = 20.0 * np.log10(rms(speech) / (behind * gain + 1e-10))
            report["crowd_levels"] = [20.0 * np.log10(rms(speech) / (level * gain)) if level else None for level in levels]
    if "noise" in recipe and not silent:
        noise = recipe["noise"]
        source = (looped(read_clip(noise["file"]), len(x), noise["start"]) if "file" in noise
                  else synthetic_noise(noise["kind"], len(x), noise["seed"]))
        added = scaled_under(speech, source, noise["snr"])
        x = x + added
        report["noise_snr"] = 20.0 * np.log10(rms(speech) / (rms(added) + 1e-10))
    if "band" in recipe:
        band = recipe["band"]
        sos = butter(4, [band["low"], band["high"]], btype="bandpass", fs=RATE, output="sos")
        x = sosfilt(sos, x).astype(np.float32)
    if "clip" in recipe and not silent:
        threshold = float(np.quantile(np.abs(x), 1.0 - recipe["clip"]["fraction"]))
        if threshold > 0:
            x = np.clip(x / threshold, -1.0, 1.0).astype(np.float32)
            report["clipped_share"] = float(np.mean(np.abs(x) >= 1.0))
    if "level" in recipe and not silent and np.any(x):     # an empty item can hold nothing at all
        gain = gain_for(x, recipe["level"]["db"])
        peak = float(np.max(np.abs(x)))
        report["peak_limited"] = peak * gain > 1.0
        x = (x * min(gain, 1.0 / peak)).astype(np.float32)
    peak = float(np.max(np.abs(x))) if len(x) else 0.0
    if peak > 1.0:                       # a microphone cannot deliver more than full scale
        x = (x / peak).astype(np.float32)
        report["scaled_to_full_scale"] = True
    return x, report
