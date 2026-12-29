"""stacks.py FOLDER   what the threads did when presses died: the thread that crashed and every other one inside the sound engine"""
import glob, json, sys
for f in sorted(glob.glob(sys.argv[1] + '/presses*.ips'))[:6]:
    head, _, body = open(f).read().partition('\n'); d = json.loads(body); images = d['usedImages']; print('=====', f.split('/')[-1], d.get('exception'), d.get('termination', {}).get('indicator'))
    for i, t in enumerate(d['threads']):
        frames = [(images[x['imageIndex']].get('name', '?'), x.get('symbol', '?')) for x in t['frames']]
        if t.get('triggered') or any(n in ('AVFAudio', 'AVFAudio-', 'CoreAudio', 'AudioToolboxCore', 'libEmbeddedSystemAUs.dylib') for n, _ in frames):
            print(f'  thread {i}{" CRASHED" if t.get("triggered") else ""} {t.get("queue", t.get("name", ""))}')
            for n, s in frames[:16]: print(f'      {n:28} {s[:120]}')
