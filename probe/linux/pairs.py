import json, os, re, subprocess, sys, time
from Xlib import XK, X, display
from Xlib.ext import xtest
app, speech, root = sys.argv[1:4]
here = os.path.dirname(os.path.abspath(__file__))
rounds = int(os.environ.get("ROUNDS", "1"))
only = os.environ.get("ONLY")
support = os.environ["XDG_DATA_HOME"] + "/openramble"
screen = display.Display()
ctrl = screen.keysym_to_keycode(XK.XK_Control_R)
ret = screen.keysym_to_keycode(XK.XK_Return)
def sh(*a, **k): return subprocess.run(a, capture_output=True, text=True, **k).stdout.strip()
def key(down, code=ctrl):
    xtest.fake_input(screen, X.KeyPress if down else X.KeyRelease, code); screen.sync()
def until(what, seconds):
    end = time.time() + seconds
    while time.time() < end:
        if what(): return True
        time.sleep(0.02)
    return False
def active():
    a = sh("xdotool", "getactivewindow"); return int(a) if a.isdigit() else 0
def find(title):
    for line in sh("wmctrl", "-l").splitlines():
        parts = line.split(None, 3)
        if len(parts) == 4 and title in parts[3]: return int(parts[0], 16)
    return 0
def names():
    return {v: k for k, v in wins.items()}
procs, wins, files = {}, {}, {}
def text(title, busy=False):
    files[title] = f"{root}/{title}.txt"
    procs[title] = subprocess.Popen([sys.executable, f"{here}/textwin.py", title, files[title]] + (["busy"] if busy else []))
    assert until(lambda: find(title), 15), title
    wins[title] = find(title)
def term():
    files["Term"] = f"{root}/term.txt"; open(files["Term"], "w").close()
    procs["Term"] = subprocess.Popen(["xterm", "-T", "Term", "-xrm", "XTerm*VT100.translations: #override Ctrl Shift <Key>V: insert-selection(CLIPBOARD)", "-xrm", "XTerm*allowTitleOps: false", "-e", f"stty -icanon -echo; cat > {files['Term']}"])
    assert until(lambda: find("Term"), 15); wins["Term"] = find("Term")
def chrome():
    page = f"{root}/page.html"
    open(page, "w").write("<title>Page:</title><textarea id=a autofocus rows=9 cols=50></textarea><script>a.oninput=()=>document.title='Page:'+a.value;onfocus=()=>a.focus()</script>")
    procs["Chrome"] = subprocess.Popen(["google-chrome", "--no-sandbox", "--no-first-run", "--disable-gpu", "--disable-sync", "--password-store=basic", f"--user-data-dir={root}/chrome", "--window-size=700,500", "file://" + page], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    assert until(lambda: find("Page:"), 40); wins["Chrome"] = find("Page:")
def content(t):
    if t == "Chrome": return sh("xdotool", "getwindowname", str(wins[t])).split("Page:")[-1].rsplit(" - ", 1)[0]
    try: return open(files[t]).read()
    except OSError: return ""
def contents(): return {t: content(t) for t in wins}
def go(t):
    sh("wmctrl", "-i", "-a", hex(wins[t])); ok = until(lambda: active() == wins[t], 5); time.sleep(0.25)
    if not ok: print("   not in front:", t)
def rows():
    try: return json.load(open(support + "/History/history.json"))
    except (OSError, ValueError): return []
bad, waiting = 0, False
def say_(sound): subprocess.run(["paplay", "--device=voice", sound], check=True)
def trial(name, start, look, wait=False, prepare=None, hands_free=False, landed_in=None):
    global bad, waiting
    if only and not re.search(only, name): return
    subprocess.run(["xclip", "-selection", "clipboard"], input="mine", text=True, stdout=subprocess.DEVNULL)
    if waiting and hands_free:  # A hold without a word takes the block of the last one away.
        go("Term"); key(True); time.sleep(1.2); key(False); time.sleep(2)
    if start: go(start)
    time.sleep(0.3)
    before, had = contents(), len(rows())
    if hands_free:
        for _ in range(2): key(True); time.sleep(0.05); key(False); time.sleep(0.1)
        time.sleep(0.2)
        talk = subprocess.Popen(["paplay", "--device=voice", speech]); time.sleep(1)
        if look: go(look)
        talk.wait(); time.sleep(0.3)
        if prepare: prepare()
        key(True); time.sleep(0.05); key(False); let_go = time.time()
    else:
        key(True); time.sleep(0.3); say_(speech); time.sleep(0.2); key(False); let_go = time.time()
        if look: sh("wmctrl", "-i", "-a", hex(wins[look]))
        if prepare: prepare()
    until(lambda: active() == wins.get(look, active()), 2)
    looked, desk = active(), sh("xdotool", "get_desktop")
    home = landed_in or start
    seen, first = [], None
    def done():
        a = active()
        if not seen or seen[-1][1] != a: seen.append((time.time(), a))
        return len(rows()) > had
    until(done, 40)
    end = time.time() + 1.4
    while time.time() < end: done(); time.sleep(0.01)
    after = contents()
    changed = {t: after[t][len(before.get(t, "")):] for t in after if after[t] != before.get(t)}
    clip = sh("xclip", "-o", "-selection", "clipboard", timeout=5)
    now, n = active(), names()
    good = clip == "mine" and (not changed if wait else list(changed) == [home] and "merican" in changed[home])
    back = now == looked and sh("xdotool", "get_desktop") == desk
    bad += not good
    waiting = not changed
    visits = " > ".join(f"{n.get(w, w)}" + (f" {1000*(seen[i+1][0]-t):.0f} ms" if i + 1 < len(seen) else "") for i, (t, w) in enumerate(seen))
    print(("ok   " if good else "FAIL ") + f"{name} | " + ("words wait" if not changed else f"landed in {list(changed)}: {[c[:40] for c in changed.values()]}") + f" | clipboard {clip[:20]!r} | {'back where they looked' if back else 'now in ' + str(n.get(now, now))} | in front: {visits}", flush=True)
text("One"); text("Two"); text("Busy", busy=True); term()
if not os.environ.get("NO_CHROME"): chrome()
log = open(root + "/log", "ab")
ramble = subprocess.Popen([app], stdout=log, stderr=log); time.sleep(7)
assert ramble.poll() is None
for r in range(rounds):
    trial("nothing moved, text", "One", None)
    trial("text > other text", "One", "Two")
    trial("text > terminal", "One", "Term")
    trial("terminal > text", "Term", "Two")
    if "Chrome" in wins:
        trial("text > browser", "Two", "Chrome")
        trial("browser > text", "Chrome", "One")
        trial("browser > terminal", "Chrome", "Term")
    trial("nothing moved, busy text", "Busy", None)
    trial("busy text > text", "Busy", "One")
    trial("text > busy text", "One", "Busy")
    trial("hands-free: text > other text", "One", "Two", hands_free=True)
    trial("minimised text > text", "One", "Two", prepare=lambda: sh("xdotool", "windowminimize", str(wins["One"])))
    def away(): sh("wmctrl", "-s", "1"); sh("wmctrl", "-i", "-r", hex(wins["Two"]), "-t", "1"); time.sleep(0.1); sh("wmctrl", "-i", "-a", hex(wins["Two"])); time.sleep(0.1)
    trial("text > text on another desktop", "One", None, prepare=away)
    def home(): sh("wmctrl", "-s", "0"); sh("wmctrl", "-i", "-r", hex(wins["Two"]), "-t", "0"); time.sleep(0.3)
    home()
    trial("text > empty desktop", "One", None, prepare=lambda: sh("wmctrl", "-s", "2"))
    home()
text("Gone")
trial("closed text > text", "Gone", "Two", wait=True, prepare=lambda: (procs["Gone"].terminate(), wins.pop("Gone"), procs["Gone"].wait()))
time.sleep(int(os.environ.get("LATER","2")))
print("Busy has in the end:", repr(content("Busy")))
print("bad:", bad)
ramble.terminate(); ramble.wait(20)
for p in procs.values(): p.terminate()
said = {w for row in rows() for w in re.findall(r"\w{6,}", row.get("text", "").lower())}
logged = open(root + "/log", errors="replace").read()
print("log:", logged[-600:] if not said & set(re.findall(r"\w{6,}", logged.lower())) else "HAS DICTATED WORDS")
