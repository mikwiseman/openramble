"""A made-up library for the Windows and Linux app: a year of numbers, three weeks of dictations, three recordings.

    world.py <support folder> [model.gguf]

To look at the real window, and to photograph it, without anybody's words in
it. The folder is the one OPENRAMBLE_SUPPORT_ROOT names; it must not exist yet.
The model is linked in place, not copied, so it has to be on the same disk.
Without a model the app asks for one. Needs numpy. To time the app with
thousands of dictations, take scripts/speed/library.py.
"""

import datetime
import json
import os
import random
import struct
import sys
import time
import uuid
import wave

import numpy as np

RATE = 16_000
APPLE = 978_307_200  # History counts its seconds from 2001.
MANIFEST = os.path.join(os.path.dirname(os.path.abspath(__file__)), "../../apps/desktop/src-tauri/model-manifest.json")
chance, noise = random.Random(5), np.random.default_rng(5)
now = time.time()
midnight = datetime.datetime.combine(datetime.date.today(), datetime.time()).timestamp()

# Days ago, hour, words. What would lie in the future was said a moment ago.
SAID = [
    (0, 15.72, "The bakery on the corner opens at seven, so I can bring fresh bread to the breakfast on Sunday."),
    (0, 14.93, "Could you move our call to Thursday at eleven? I need one more day for the drawings."),
    (0, 12.4, "Thanks, the plan looks good to me. Let's start with the small room, paint it on Monday, and hang the shelves once the walls are dry."),
    (0, 11.8, "Завтра в десять встречаемся у входа. Возьми, пожалуйста, ключи от лодки."),
    (0, 11.7, "Please water the tomatoes tonight."),
    (0, 9.27, "I walked along the river this morning and thought about the talk. The first part is too long. We could begin with the picture of the bridge, tell the short story about the engineer, and only then show the numbers. People remember the story, and the numbers will make sense afterwards. I will try a new version tomorrow and send it to you before lunch."),
    (0, 9.2, "Morgen um zehn treffen wir uns am Eingang vom Zoo."),
    (1, 18.1, "First buy the paint, then call the electrician, and after that measure the kitchen window again, because the old number was wrong."),
    (1, 16.4, "The new lamp is lovely. Where did you find it?"),
    (1, 13.2, "Write to the printer: we need two hundred postcards, matte paper, rounded corners, by the end of next week."),
    (1, 10.5, "Je passe te prendre à huit heures devant la gare."),
    (2, 17.3, "Remind me to ask about the train to the lake. The early one had no space for bikes last summer."),
    (2, 11.1, "The garden needs a shorter hose and a better plan."),
    (3, 15.0, "Let's keep the title short. One word, large, and nothing else on the page."),
    (3, 9.4, "Happy birthday! I hope the day is as warm as the soup you made for us in October."),
    (5, 14.2, "Test the kite before Saturday. The left string is a little longer than the right one."),
    (6, 12.9, "The workshop has room for twelve people. Bring your own pencils, everything else is on the table."),
    (8, 10.1, "I liked the second song the most. It sounds like rain on a tin roof."),
    (21, 16.0, "Two tickets for the evening show, please, somewhere near the aisle."),
]
WRITTEN = {
    "open ramble": "OpenRamble",
    "saint exupery": "Saint-Exupéry",
    "lake constance": "Lake Constance",
    "maya": "Maja",
    "my address": "12 Orchard Lane\nMillbrook",
    "rust": "Rust",
    "figma": "Figma",
    "post graph": "PostgreSQL",
    "bye for now": "Talk soon,\nRobin",
}
TALK = [
    "Good morning, everybody. Can you hear me well?",
    "Yes, very well. Let me close the door, then we can begin.",
    "I looked at the plan for the spring market again. We have forty stalls this year, eight more than last time.",
    "Eight more is good news, but we need a second row of lights then.",
    "I asked the workshop. They can build the lights by the end of March, and they would paint them for us too.",
    "What about the music? Last year the stage was too close to the food, and people could not talk.",
    "We move it to the old oak. There is enough room, and the ground is flat.",
    "Good. Then the children's corner can have the place by the fountain.",
    "I will draw a new map tonight and send it to everyone tomorrow morning.",
    "Please add the bike racks. We forgot them last year, and the fence was full.",
    "Done. One more thing: the baker asks if she can come at five to set up her oven.",
    "At five the gate is still closed. I can give her my key.",
    "Perfect. Then we have everything for today.",
    "See you on Friday. Bring the map.",
]


def an_id():
    return str(uuid.UUID(int=chance.getrandbits(128), version=4))


def moment(days_ago, hour):
    return min(midnight - days_ago * 86_400 + hour * 3600, now - 90)


def voice(seconds):
    """Something that rises, falls and pauses as speech does. It says nothing."""
    loud = np.zeros(int(seconds * RATE))
    at = 0.15
    while at < seconds - 0.25:
        start, length, level = at, chance.uniform(1.0, 3.2), chance.uniform(0.35, 1)
        while at < min(seconds - 0.2, start + length):
            syllable = chance.uniform(0.10, 0.24)
            a, b = int(at * RATE), min(len(loud), int((at + syllable) * RATE))
            breath = 0.45 + 0.55 * abs(np.sin(np.pi * (at - start) / (length + 0.1) + 0.35))
            loud[a:b] = level * breath * chance.uniform(0.55, 1) * np.hanning(b - a)
            at += syllable * 0.86
        at += chance.uniform(0.18, 0.75)
    pitch = 140 + 18 * np.sin(2 * np.pi * 0.7 * np.arange(len(loud)) / RATE)
    turn = 2 * np.pi * np.cumsum(pitch) / RATE
    tone = sum(np.sin(k * turn) / k for k in (1, 2, 3, 5, 8))
    return (np.clip(loud * (tone * 0.22 + noise.normal(0, 0.05, len(loud))), -1, 1) * 26_000).astype("<i2")


def write_wav(path, sound, channels=1):
    with wave.open(path, "wb") as file:
        file.setnchannels(channels)
        file.setsampwidth(2)
        file.setframerate(RATE)
        file.writeframes(sound.tobytes())


def write_json(path, value):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as file:
        json.dump(value, file, ensure_ascii=False)


def flag(seconds, label=None):
    return {"id": an_id(), "offset_ms": seconds * 1000, "label": label, "created_at_ms": int(now * 1000)}


def dictations(root):
    """The dictations of SAID. Returns the flag in the longest one."""
    os.makedirs(f"{root}/History")
    rows, flags = [], {}
    for days_ago, hour, text in SAID:
        one = an_id()
        date = moment(days_ago, hour) - APPLE
        rows.append({"id": one, "date": date, "text": text, "audioFileName": f"{one}.wav"})
        write_wav(f"{root}/History/{one}.wav", voice(max(1.8, len(text.split()) / 2.55)))
        if len(text) == max(len(said[2]) for said in SAID):
            flags[one] = [flag(9, "The bridge")]
    write_json(f"{root}/History/history.json", rows)
    return flags


def recording(root, days_ago, hour, title, seconds, lines):
    one = an_id()
    folder = f"{root}/Recordings/{one}"
    os.makedirs(folder)
    is_mine = (np.arange(seconds * RATE) // (RATE * 7)) % 2 == 0
    tracks = [(voice(seconds) * mine).astype("<i2") for mine in (is_mine, ~is_mine)]
    write_wav(f"{folder}/audio.wav", np.column_stack(tracks), 2)
    # The line under a recording: the loudest sample of each tenth of a second.
    step = RATE // 10
    peaks = [np.abs(track.astype(float)).reshape(-1, step).max(1) / 32_767 * 255 for track in tracks]
    with open(f"{folder}/peaks.bin", "wb") as file:
        file.write(b"ORPK" + struct.pack("<HHII", 1, 2, step, len(peaks[0])))
        file.write(np.column_stack(peaks).astype(np.uint8).tobytes())
    started = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(moment(days_ago, hour)))
    heard = {"wasRequested": True, "everDeliveredBuffers": True, "everDeliveredAudio": True}
    write_json(f"{folder}/meta.json", {
        "schemaVersion": 2, "id": one, "startedAt": started, "duration": float(seconds), "title": title,
        "sampleRate": RATE, "channelLayout": ["microphone", "system"], "systemAudio": heard, "pauses": [], "gaps": [],
        "endReason": "stoppedByUser", "transcriptionState": "complete", "captureKind": "audio",
        "speakerNames": {}, "speakerEmbeddings": {},
    })
    said, at = [], 1.0
    for number, text in enumerate(lines):
        length = len(text.split()) / 2.6 + 0.2
        said.append({
            "id": an_id(), "channel": "system" if number % 2 else "microphone",
            "start": round(at, 2), "end": round(at + length, 2), "text": text, "isFailed": False,
        })
        at += length + 0.8
    frames = seconds * RATE
    decoded = ["microphone", frames, "system", frames]
    write_json(f"{folder}/transcript.json", {"schemaVersion": 1, "utterances": said, "decodedFrames": decoded})
    return one


def numbers(root):
    days = []
    for days_ago in range(365, -1, -1):
        day = datetime.date.today() - datetime.timedelta(days=days_ago)
        if days_ago > 4 and (chance.random() < 0.16 or (day.weekday() > 4 and chance.random() < 0.5)):
            continue
        season = max(0, 0.55 + 0.45 * np.sin(days_ago / 17) + 0.3 * np.sin(days_ago / 5.1))
        words = int(max(20, (260 + 900 * season) * chance.uniform(0.35, 1.25) * (1 - days_ago / 730)))
        days.append({"day": int(day.strftime("%Y%m%d")), "words": words, "takes": max(1, words // chance.randint(16, 60))})
    words = sum(day["words"] for day in days)
    takes = sum(day["takes"] for day in days)
    write_json(f"{root}/stats.json", {
        "total_words": words, "total_speaking_seconds": words / 152 * 60, "total_takes": takes, "daily_activity": days,
    })


def model(root, file):
    with open(MANIFEST, encoding="utf-8") as text:
        manifest = json.load(text)
    folder = f"{root}/Models/{manifest['modelID']}/{manifest['revision']}"
    engine = f"{folder}/{manifest['repository'].split('/')[-1]}"
    os.makedirs(engine)
    part = manifest["files"][0]
    place = f"{engine}/{part['path']}"
    os.link(file, place)
    installed = {"path": part["path"], "byteCount": part["byteCount"], "modifiedAt": os.stat(place).st_mtime - APPLE}
    write_json(f"{folder}/.ready.json", {
        "revision": manifest["revision"], "runtimeVersion": manifest["runtimeVersion"], "fileCount": 1,
        "totalByteCount": part["byteCount"], "verifiedAt": now - APPLE, "installedFiles": [installed],
    })


def main(root, file=None):
    os.makedirs(root)
    flags = dictations(root)
    market = recording(root, 0, 12.62, "Spring market", 412, TALK)
    flags[market] = [flag(51, "Lights by the end of March"), flag(154)]
    recording(root, 2, 15.5, "Boat repair", 187, TALK[4:9])
    recording(root, 4, 10.0, None, 95, TALK[8:12])
    write_json(f"{root}/moment-flags.json", flags)
    numbers(root)
    replacements = [{"spoken": spoken, "written": written} for spoken, written in WRITTEN.items()]
    write_json(f"{root}/dictionary.json", {"openRambleDictionary": 1, "replacements": replacements})
    if file:
        model(root, file)


main(*sys.argv[1:])
