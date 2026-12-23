"""A made-up library of 0.67.1 with unfinished dictations, one of them damaged, and what the next version makes of it."""
import glob, hashlib, json, math, os, platform, shutil, struct, subprocess, sys, time
T = sys.argv[1]; LIB = os.path.expanduser('~/Library/Application Support/OpenRamble'); ID = 'is.waiwai.dictation'
def run(*c, **k): return subprocess.run(c, capture_output=True, text=True, **k)
def sha(p): return hashlib.sha256(open(p, 'rb').read()).hexdigest()[:12]
def wav(path, seconds, there=None, closed=True, tone=220):
    n = int(seconds * 16000) * 2
    body = b''.join(struct.pack('<h', int(6000 * math.sin(i * tone * 6.283 / 16000))) for i in range(int((there or seconds) * 16000)))
    open(path, 'wb').write(b'RIFF' + struct.pack('<I', 36 + n if closed else 36) + b'WAVEfmt ' + struct.pack('<IHHIIHH', 16, 1, 1, 16000, 32000, 2, 16) + b'data' + struct.pack('<I', n if closed else 0) + body)
def spoken(path, stamp): run('touch', '-t', stamp, path)
def folder(name):
    d = f'{LIB}/{name}'; return {f: (sha(f'{d}/{f}'), os.path.getsize(f'{d}/{f}')) for f in sorted(os.listdir(d))} if os.path.isdir(d) else {}
def entries():
    try: return json.load(open(f'{LIB}/History/history.json'))
    except FileNotFoundError: return []
def state(what):
    e = entries(); own = [x for x in e if not x['text']]; named = {x.get('audioFileName') for x in e}; loose = [f for f in folder('History') if f.endswith(('.wav', '.flac')) and f not in named]
    print(f'== {what}: {len(e)} in the list, without words {len(own)}')
    for x in own: print('     list  ', x.get('audioFileName'), 'unfinished' if x.get('isUnfinished') else '', time.strftime('%d %b %H:%M', time.localtime(x['date'] + 978307200)), f"{x.get('durationSeconds') or 0:.1f} s", folder('History').get(x.get('audioFileName'), ('NO SOUND',))[0])
    for d in ('RecoveredAudio', 'Takes'):
        for f, (h, n) in folder(d).items(): print('     ' + d.ljust(15), f, h, n)
    if loose: print('     in History, named by nobody:', loose)
    sys.stdout.flush(); return e
def install(dmg):
    m = f'{T}/m'; run('hdiutil', 'attach', '-nobrowse', '-mountpoint', m, dmg, check=True); src = glob.glob(m + '/*.app')[0]
    for a in ('OpenRamble', 'Ramble'): shutil.rmtree(f'/Applications/{a}.app', ignore_errors=True)
    app = '/Applications/' + os.path.basename(src); run('ditto', src, app, check=True); run('hdiutil', 'detach', m)
    v = run('defaults', 'read', app + '/Contents/Info', 'CFBundleShortVersionString').stdout.strip(), run('defaults', 'read', app + '/Contents/Info', 'CFBundleVersion').stdout.strip()
    print('installed', *v); return app
def alive(): return run('pgrep', '-f', '/Applications/.*Ramble.app/Contents/MacOS/').stdout.split()
def start(app, picture):
    run('open', app, '--args', *SET); time.sleep(8); run('open', app)
    last, same = None, 0
    for _ in range(30):
        time.sleep(3); now = (json.dumps(entries()), str(folder('RecoveredAudio')), str(folder('Takes'))); same = same + 1 if now == last else 0; last = now
        if same >= 5: break
    run('osascript', '-e', f'tell application "System Events" to tell (first process whose bundle identifier is "{ID}")', '-e', 'set frontmost to true', '-e', 'set position of window 1 to {0, 30}', '-e', 'set size of window 1 to {1000, 700}', '-e', 'end tell')
    time.sleep(3); run('screencapture', '-x', f'{T}/look/{picture}.png'); print('running:', bool(alive()))
def quit_():
    run('osascript', '-e', f'tell application id "{ID}" to quit'); 
    for _ in range(20):
        if not alive(): return
        time.sleep(1)
    print('it did not quit when asked'); run('pkill', '-f', '/Applications/.*Ramble.app/Contents/MacOS/'); time.sleep(3)
for k in ('onboardingCompleted', 'systemAudioIntroShown'): run('defaults', 'write', ID, k, '-bool', 'YES')
for k in ('SUEnableAutomaticChecks', 'detectCalls', 'spotlightIndexingEnabled'): run('defaults', 'write', ID, k, '-bool', 'NO')
SET = []; found = glob.glob(T + '/world/**/arguments', recursive=True)
if found:
    os.makedirs(os.path.dirname(LIB), exist_ok=True); shutil.copytree(os.path.dirname(found[0]) + '/OpenRamble', LIB, dirs_exist_ok=True); SET = open(found[0]).read().splitlines()
    if platform.mac_ver()[0].startswith('15'): os.path.exists(LIB + '/ramble-stats.json') and os.remove(LIB + '/ramble-stats.json')
for d in ('History', 'RecoveredAudio', 'Takes'): os.makedirs(f'{LIB}/{d}', exist_ok=True)
R = LIB + '/RecoveredAudio/'
GOOD, NOISE, CUT = 'recording-2026-12-22T10-15-00Z-a1b2c3d4.wav', 'recording-2026-12-21T18-40-00Z-e5f6a7b8.wav', 'recording-2026-12-20T09-05-00Z-c0c1c2c3.wav'
wav(R + GOOD, 5); spoken(R + GOOD, '202612221015'); open(R + NOISE, 'wb').write(b'\7' * 64000); spoken(R + NOISE, '202612211840'); wav(R + CUT, 20, there=3, tone=330); spoken(R + CUT, '202612200905')
wav(LIB + '/Takes/take-before.wav', 4, closed=False, tone=440); spoken(LIB + '/Takes/take-before.wav', '202612231200')
state('the library before anything runs'); app = install(glob.glob(T + '/old/*.dmg')[0]); start(app, '1-0671'); quit_(); e0 = state('after 0.67.1')
new = glob.glob(T + '/new/*.dmg')
if not new: print('there is no 0.68 to go on with'); sys.exit(0)
wav(LIB + '/Takes/take-last.wav', 6, closed=False, tone=550); run('touch', '-t', time.strftime('%Y%m%d%H%M', time.localtime(time.time() - 900)), LIB + '/Takes/take-last.wav')
print('and 0.67.1 ended in the middle of one more'); before = {f: h for f, (h, _) in folder('RecoveredAudio').items()}
app = install(new[0]); start(app, '2-first-start'); quit_(); e1 = state('after the first start of 0.68'); one = folder('RecoveredAudio'), folder('Takes')
start(app, '3-second-start'); quit_(); e2 = state('after the second start')
bad = []
def need(ok, what): print('ok   ' if ok else 'WRONG', what); ok or bad.append(what)
u = [x for x in e1 if x.get('isUnfinished')]; h = folder('History'); names = [x['audioFileName'] for x in u]
need({x['id'] for x in e0} <= {x['id'] for x in e1}, 'every dictation of before is still in the list')
need(GOOD in names and h.get(GOOD, ('',))[0] == before[GOOD], 'the good one is in the list with exactly its sound')
need(all(f in names and h[f][0] == before[f] for f in before if f != NOISE and f.endswith('.wav')), 'so is every other one that can be read')
need(len(u) == len([f for f in before if f != NOISE and f.endswith('.wav')]) + 1, 'and the one that 0.67.1 ended in')
need([x['date'] for x in e1] == sorted((x['date'] for x in e1), reverse=True), 'the list goes by date')
need([f for f in one[0] if f.endswith('.wav')] == [NOISE] and one[0][NOISE][0] == before[NOISE], 'the damaged one is untouched in its folder, and nothing else is')
need(not [f for f in one[1] if f.endswith('.wav')], 'nothing is left in Takes')
need(e2 == e1, 'the second start changes nothing in the list'); need(folder('RecoveredAudio') == one[0], 'and nothing in the folder')
print('ALL RIGHT' if not bad else f'{len(bad)} WRONG'); sys.exit(bool(bad))
