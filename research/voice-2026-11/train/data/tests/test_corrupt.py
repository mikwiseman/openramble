import numpy as np
import pytest
import soundfile as sf
from conftest import RATE, speechlike, write_clip

from data import corrupt
from data.audio import level_db, rms


def snr_db(speech, mixed):
    return 20 * np.log10(rms(speech) / rms(mixed - speech))


@pytest.mark.parametrize("kind", ["white", "pink", "brown"])
@pytest.mark.parametrize("snr", [0.0, 5.0, 12.5, 30.0])
def test_synthetic_noise_level_is_met(kind, snr):
    clean = speechlike(6.0, 1)
    noisy, report = corrupt.apply(clean, {"noise": {"kind": kind, "seed": 3, "snr": snr}})
    assert abs(snr_db(clean, noisy) - snr) < 0.5
    assert abs(report["noise_snr"] - snr) < 0.5


def test_noise_from_a_file_is_met_and_resampled(workdir):
    noise = np.random.default_rng(0).standard_normal(8000 * 2).astype(np.float32) * 0.1
    sf.write(str(workdir / "noise-8k.wav"), noise, 8000)          # 2 s at 8 kHz: resampled, then looped
    clean = speechlike(7.0, 2)
    for snr in (3.0, 17.0):
        noisy, _ = corrupt.apply(clean, {"noise": {"file": str(workdir / "noise-8k.wav"), "start": 0.4, "snr": snr}})
        assert abs(snr_db(clean, noisy) - snr) < 0.5


def test_second_voice_level_is_met(workdir):
    other = write_clip(workdir / "other.wav", 3.0, 9)
    clean = speechlike(5.0, 4)
    for snr in (5.0, 20.0):
        mixed, report = corrupt.apply(clean, {"voice": {"audio": str(other), "offset": 0.0, "duration": 3.0,
                                                        "start": 0.25, "snr": snr}})
        assert abs(snr_db(clean, mixed) - snr) < 0.5
        assert abs(report["voice_snr"] - snr) < 0.5


@pytest.mark.parametrize("target", [-50.0, -45.0, -35.0, -25.0, -20.0])
def test_level_targets_are_met(target):
    out, report = corrupt.apply(speechlike(4.0, 5), {"level": {"db": target}})
    assert not report["peak_limited"]
    assert abs(level_db(out) - target) < 0.5


def test_level_never_exceeds_full_scale():
    out, report = corrupt.apply(speechlike(4.0, 5), {"level": {"db": -3.0}})
    assert report["peak_limited"] and abs(np.max(np.abs(out)) - 1.0) < 1e-6


def test_simulated_room_keeps_length_and_starts_with_the_direct_sound():
    response = corrupt.simulated_room(0.6, 3.0, seed=1)
    assert response[0] == 1.0 and len(response) == int(0.6 * RATE)
    tail = float(np.sum(response[1:].astype(np.float64) ** 2))
    assert abs(10 * np.log10(1.0 / tail) - 3.0) < 0.01                       # direct over echo, as asked
    clean = speechlike(3.0, 6)
    out, _ = corrupt.apply(clean, {"room": {"rt60": 0.6, "drr": 3.0, "seed": 1}})
    assert len(out) == len(clean)


def test_room_from_a_file_starts_at_its_peak(workdir):
    response = np.zeros(4000, dtype=np.float32)
    response[300], response[301:] = 0.5, 0.05 * np.random.default_rng(0).standard_normal(3699)
    sf.write(str(workdir / "rir.wav"), response, RATE, subtype="FLOAT")
    loaded = corrupt.file_room(str(workdir / "rir.wav"))
    assert loaded[0] == 1.0 and len(loaded) == 3700


def test_band_removes_what_is_outside():
    white = np.random.default_rng(0).standard_normal(RATE * 4).astype(np.float32) * 0.1
    out, _ = corrupt.apply(white, {"band": {"low": 300.0, "high": 3400.0}})
    spectrum = np.abs(np.fft.rfft(out)) ** 2
    frequency = np.fft.rfftfreq(len(out), 1 / RATE)
    inside = spectrum[(frequency > 600) & (frequency < 3000)].mean()
    outside = spectrum[frequency > 6000].mean()
    assert 10 * np.log10(inside / outside) > 30


def test_clipping_drives_the_asked_share_to_full_scale():
    out, report = corrupt.apply(speechlike(4.0, 7), {"clip": {"fraction": 0.02}})
    assert np.max(np.abs(out)) <= 1.0
    assert 0.015 < report["clipped_share"] < 0.03


def test_plans_and_results_follow_the_seed():
    settings = corrupt.Settings(room=1, voice=1, noise=1, band=1, clip=1, level=1)
    voice = {"audio": "x.wav", "offset": 0.0, "duration": 2.0}
    first = corrupt.plan(np.random.default_rng(11), settings, [], [], voice)
    second = corrupt.plan(np.random.default_rng(11), settings, [], [], voice)
    third = corrupt.plan(np.random.default_rng(12), settings, [], [], voice)
    assert first == second and first != third
    first.pop("voice")
    clean = speechlike(3.0, 8)
    assert np.array_equal(corrupt.apply(clean, first)[0], corrupt.apply(clean, first)[0])


def test_quiet_target_down_to_minus_fifty_after_everything():
    clean = speechlike(5.0, 9)
    recipe = {"room": {"rt60": 0.4, "drr": 0.0, "seed": 2}, "noise": {"kind": "pink", "seed": 4, "snr": 10.0},
              "band": {"low": 300.0, "high": 3400.0}, "level": {"db": -50.0}}
    out, _ = corrupt.apply(clean, recipe)
    assert abs(level_db(out) - (-50.0)) < 0.5


def test_real_noise_and_rooms_are_used_when_folders_are_given(workdir):
    (workdir / "noise" / "musan").mkdir(parents=True)
    (workdir / "rirs").mkdir()
    write_clip(workdir / "noise" / "musan" / "n1.wav", 2.0, 1)
    response = np.zeros(800, dtype=np.float32)
    response[10], response[11:] = 1.0, 0.01
    sf.write(str(workdir / "rirs" / "r1.wav"), response, RATE, subtype="FLOAT")
    settings = corrupt.Settings(room=1, noise=1, noise_dir=str(workdir / "noise"), rir_dir=str(workdir / "rirs"))
    recipe = corrupt.plan(np.random.default_rng(0), settings, corrupt.audio_files(settings.noise_dir),
                          corrupt.audio_files(settings.rir_dir), None)
    assert recipe["noise"]["file"].endswith("n1.wav") and recipe["room"]["file"].endswith("r1.wav")
    clean = speechlike(3.0, 2)
    noisy, report = corrupt.apply(clean, recipe)
    assert len(noisy) == len(clean) and abs(report["noise_snr"] - recipe["noise"]["snr"]) < 0.5
