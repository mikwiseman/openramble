"""Years of made-up History for the Windows and Linux app, in its own formats, to time it with.

    library.py <support folder> <dictations> <recordings> <model.gguf>

The first recording lasts an hour. The model is linked in place, not copied.
"""

import json, os, random, struct, sys, time, uuid

root, count, meetings, model = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), sys.argv[4]
rng = random.Random(7)
SYL = "ka lo mi ran ter vo shi pel dor en ta ru sel min gar fo li ne sto ber wa cru pi mon".split()
VOCAB = ["".join(rng.choice(SYL) for _ in range(rng.randint(1, 4))) for _ in range(6000)]
def words(n):
    return " ".join(VOCAB[min(int(rng.paretovariate(0.9)) - 1, 5999)] if rng.random() < .6 else rng.choice(VOCAB) for _ in range(n)).capitalize() + "."
def uid(): return str(uuid.UUID(int=rng.getrandbits(128), version=4))
def wav(seconds, channels, rate=16000):
    size = int(seconds * rate) * channels * 2
    return b"RIFF" + struct.pack("<I", 36 + size) + b"WAVEfmt " + struct.pack("<IHHIIHH", 16, 1, channels, rate, rate * channels * 2, channels * 2, 16) + b"data" + struct.pack("<I", size), size
now = time.time() - 60 * 60
os.makedirs(root + "/History", exist_ok=True)
rows, ids = [], []
head, size = wav(0.1, 1); sound = head + bytes(size)
for at in range(count):
    one = uid(); ids.append(one)
    rows.append({"id": one, "date": now - at * 1200 - 978307200.0, "text": words(rng.randint(8, 60)), "audioFileName": one + ".wav"})
    open(f"{root}/History/{one}.wav", "wb").write(sound)
json.dump(rows, open(root + "/History/history.json", "w"), separators=(",", ":"), ensure_ascii=False)

def iso(t): return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(t))
def transcript(total, seconds):
    out, at, said = [], 0.0, 0
    each = seconds / (total / 15)
    while said < total:
        out.append({"id": uid(), "channel": rng.choice(["microphone", "system"]), "start": round(at, 2), "end": round(at + each * .9, 2), "text": words(15), "isFailed": False})
        at += each; said += 15
    return {"schemaVersion": 1, "utterances": out, "decodedFrames": ["microphone", int(seconds * 16000), "system", int(seconds * 16000)]}
for at in range(meetings):
    one = str(uuid.UUID(int=at + 1, version=4))
    seconds = 3600 if at == 0 else rng.randint(120, 1500)
    folder = f"{root}/Recordings/{one}"; os.makedirs(folder, exist_ok=True)
    head, size = wav(seconds, 2)
    with open(folder + "/audio.wav", "wb") as f:
        f.write(head); f.truncate(len(head) + size)
    json.dump({"schemaVersion": 2, "id": one, "startedAt": iso(now - at * 86400), "duration": seconds, "sampleRate": 16000, "channelLayout": ["microphone", "system"], "systemAudio": {"wasRequested": True, "everDeliveredBuffers": True, "everDeliveredAudio": True}, "pauses": [], "gaps": [], "endReason": "stoppedByUser", "transcriptionState": "complete", "captureKind": "audio", "speakerNames": {}, "speakerEmbeddings": {}}, open(folder + "/meta.json", "w"))
    json.dump(transcript(int(seconds * 2.5), seconds), open(folder + "/transcript.json", "w"))
manifest = json.load(open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "../../apps/desktop/src-tauri/model-manifest.json")))
folder = f"{root}/Models/{manifest['modelID']}/{manifest['revision']}"
engine = folder + "/" + manifest["repository"].split("/")[-1]
os.makedirs(engine, exist_ok=True)
file = manifest["files"][0]
place = engine + "/" + file["path"]
if not os.path.exists(place): os.link(model, place)
json.dump({"revision": manifest["revision"], "runtimeVersion": manifest["runtimeVersion"], "fileCount": 1, "totalByteCount": file["byteCount"], "verifiedAt": time.time() - 978307200, "installedFiles": [{"path": file["path"], "byteCount": file["byteCount"], "modifiedAt": os.stat(place).st_mtime - 978307200}]}, open(folder + "/.ready.json", "w"))
print("history.json", os.path.getsize(root + "/History/history.json"), "bytes;", count, "dictations;", meetings, "recordings")
