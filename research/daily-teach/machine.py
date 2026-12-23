"""The rented machine: start it, send the pieces, fetch the texts, delete everything there, stop it. Used by teach.py.

The sound lies only in the machine's memory (/dev/shm), never on a disk. The machine switches itself off 45 minutes after it
starts, whatever happens to this Mac. Addresses, ids and keys come from ~/.openramble/teach/config.json.
"""
import hashlib
import json
import re
import shutil
import subprocess
import tempfile
import time
from pathlib import Path

import rules

HERE = Path(__file__).resolve().parent
THERE = "/dev/shm/teach"
OFF = ("STOPPED", "STOPPING", "DELETING", "GONE")
NEEDED = ("nebius", "project", "subnet", "filesystem", "ssh_key", "ssh_public", "weights", "env", "teacher", "machines")


class Stop(Exception):
    """A plain sentence for the person. Never holds dictated words."""


def ready(s):
    lacks = [k for k in NEEDED if not s.get(k)]
    if lacks:
        raise Stop("the server part is not set up yet, config.json lacks: " + ", ".join(lacks))


def small(s):
    """The settings of a run with the small teachers. Their names and weights lie in the pack, see server/small.py."""
    own = s.get("small") or {}
    lacks = [f"small.{k}" for k in ("env", "weights") if not own.get(k)] + [f"small.weights of {n}" for n, w in (own.get("weights") or {}).items() if not w]
    if lacks:
        raise Stop("the server part is not set up yet, config.json lacks: " + ", ".join(lacks))
    return {**s, **own, "weights": "small", "teacher": "small"}


def describe(s, m):
    """The machine as Nebius wants it. Its own timer switches it off after every start, not only the first."""
    minutes = s.get("minutes", 45)
    init = f"""#cloud-config
users:
  - name: ubuntu
    groups: sudo
    shell: /bin/bash
    sudo: ALL=(ALL) NOPASSWD:ALL
    ssh_authorized_keys:
      - {s['ssh_public']}
write_files:
  - path: /etc/systemd/system/teach-off.service
    content: |
      [Service]
      Type=oneshot
      ExecStart=/usr/bin/systemctl poweroff
  - path: /etc/systemd/system/teach-off.timer
    content: |
      [Timer]
      OnBootSec={minutes}min
      AccuracySec=1s
      [Install]
      WantedBy=timers.target
runcmd:
  - systemctl daemon-reload
  - systemctl enable --now teach-off.timer
"""
    spec = {"resources": {"platform": m["platform"], "preset": m["preset"]}, "gpu_cluster": {},
            "network_interfaces": [{"subnet_id": s["subnet"], "name": "eth0", "ip_address": {}, "public_ip_address": {}}],
            "boot_disk": {"attach_mode": "READ_WRITE", "managed_disk": {"name": m["name"] + "-boot", "spec": {
                "size_gibibytes": str(s.get("disk_gb", 60)), "type": "NETWORK_SSD",
                "source_image_family": {"image_family": s.get("image", "ubuntu24.04-cuda13.0"), "parent_id": s["images"]}, "disk_encryption": {}}}},
            # Nebius cannot attach a shared disk for reading only (23 Dec 2026), so run.sh mounts it that way and checks it
            "filesystems": [{"attach_mode": "READ_WRITE", "mount_tag": "shared", "existing_filesystem": {"id": s["filesystem"]}}],
            "cloud_init_user_data": init, "recovery_policy": "FAIL"}
    if m.get("spot"):
        spec.update(preemptible={"on_preemption": "STOP"}, follows_spot_price={})
    return {"metadata": {"parent_id": s["project"], "name": m["name"]}, "spec": spec}


def nebius(s, *a, timeout=120):
    try:
        r = subprocess.run([*s["nebius"], *a, "--format", "json"], stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=timeout)
        return json.loads(r.stdout or "{}") if r.returncode == 0 else None
    except (subprocess.TimeoutExpired, ValueError, OSError):
        return None


def price(s, m):
    """Dollars an hour from the provider's own calculator, asked anew before every run. None if it does not answer."""
    d = nebius(s, "billing", "v1alpha1", "calculator", "estimate", json.dumps({"resource_spec": {"compute_instance_spec": describe(s, m)}}))
    try:
        return float(d["hourly_cost"]["general"]["total"]["cost"])
    except (TypeError, KeyError, ValueError):
        return None


def disk(s):
    """Dollars a month for the disk of one stopped machine. The provider's calculator leaves it out."""
    return s.get("disk_gb", 60) * .0706


def find(s, m):
    """(id, state, address) of our machine; state GONE if there is none, ? if the provider does not answer."""
    d = nebius(s, "compute", "instance", "list", "--parent-id", s["project"])
    if d is None:
        return "", "?", ""
    for i in d.get("items", []):
        if i["metadata"]["name"] == m["name"]:
            net = (i["status"].get("network_interfaces") or [{}])[0]
            return i["metadata"]["id"], i["status"]["state"], (net.get("public_ip_address") or {}).get("address", "").split("/")[0]
    return "", "GONE", ""


def switch_off(s, m, sleep=time.sleep):
    """Asks until the machine is off. True only when the provider says so."""
    for _ in range(30):
        i, state, _ = find(s, m)
        if state in OFF:
            return True
        if i:
            nebius(s, "compute", "instance", "stop", "--id", i, timeout=300)
        sleep(s.get("wait", 10))
    return False


def ssh(s, address, known, command, timeout, **kw):
    try:
        return subprocess.run([*s.get("ssh", ["/usr/bin/ssh"]), "-i", str(Path(s["ssh_key"]).expanduser()), "-o", "IdentitiesOnly=yes", "-o", "BatchMode=yes", "-o", "ConnectTimeout=10",
                               "-o", "ServerAliveInterval=15", "-o", f"UserKnownHostsFile={known}", "-o", "StrictHostKeyChecking=accept-new", f"ubuntu@{address}", command],
                              capture_output=True, timeout=max(1, timeout), **({} if kw else {"stdin": subprocess.DEVNULL}), **kw)
    except subprocess.TimeoutExpired:
        return subprocess.CompletedProcess([], 124, b"", b"")


FAULT = re.compile(rb"^(a fault: \w+ in [\w.]+, line \d+)$", re.M)          # nothing else that a machine says is shown
TRAINED = re.compile(rb"^(taught \d+ pieces of \d+, [\d.]+ min)$", re.M)
NUMBERS = ("s1.f16", "s2.f16", "s3.f16")


def tar(folder):
    return subprocess.Popen(["/usr/bin/tar", "-C", str(folder), "-cf", "-", "."], stdout=subprocess.PIPE)


def train(s, address, known, folder, left, say):
    """The lessons in `folder` go to the machine's memory, three files of numbers and the texts of the public clips come back into folder/out."""
    if left() < 9 * 60:
        raise Stop("no time was left for it")
    for f in ("train.sh", "learn.py"):
        shutil.copyfile(HERE / "server" / f, folder / f)
    with tar(folder) as t:
        sent = ssh(s, address, known, f"umask 077 && rm -rf {THERE}/train && mkdir {THERE}/train && tar -C {THERE}/train -xf - && mv {THERE}/train/train.sh {THERE}/train/learn.py {THERE}/", 300, stdin=t.stdout)
    if sent.returncode:
        raise Stop("the lessons did not arrive whole")
    own, begin = s["training"], time.time()
    done = ssh(s, address, known, f"bash {THERE}/train.sh {own['env']} {own['scripts']} {own['settings']}", min(900, left() - 240))
    if done.returncode:
        fault = FAULT.search(done.stdout or b"")
        raise Stop(f"it did not finish (step {done.returncode}, see server/train.sh)" + (f": {fault[1].decode()}" if fault else ""))
    names = " ".join((*NUMBERS, "known.jsonl"))
    got = ssh(s, address, known, f"cd {THERE}/train/out && cat {names} && cat {names} | sha256sum | cut -c1-64", 120).stdout
    body, check = got[:-65], got[-65:].strip()
    if hashlib.sha256(body).hexdigest().encode() != check or len(body) <= 3 * rules.NUMBERS_BYTES:
        raise Stop("its numbers did not come back whole")
    (folder / "out").mkdir()
    for n, f in enumerate(NUMBERS):
        (folder / "out" / f).write_bytes(body[n * rules.NUMBERS_BYTES:(n + 1) * rules.NUMBERS_BYTES])
    (folder / "out/known.jsonl").write_bytes(body[3 * rules.NUMBERS_BYTES:])
    told = TRAINED.search(done.stdout or b"")
    say(f"Three trainings in {(time.time() - begin) / 60:.1f} min" + (f": {told[1].decode()}" if told else ""))


def work(s, m, pack, known, until, then, say, sleep=time.sleep):
    """Everything between the machine being on and being switched off. The texts go to then(texts, version of the teacher). It keeps them on the
    Mac first and then gives the folders to train on, one after the other. Whatever goes wrong with a training, the texts are safe."""
    left = lambda: until - time.time()
    address = ""
    for _ in range(60):
        _, state, address = find(s, m)
        if state == "RUNNING" and address and ssh(s, address, known, "true", 20).returncode == 0:
            break
        sleep(s.get("wait", 10))
    else:
        raise Stop("the machine did not answer")
    # a new machine answers before its first set-up is over, and the timer runs only after that. Without "linger" the system empties /dev/shm ten
    # seconds after our last login, in the middle of a run if the Mac is slow with the lessons
    if ssh(s, address, known, "cloud-init status --wait > /dev/null; sudo loginctl enable-linger ubuntu; systemctl is-active teach-off.timer", 300).stdout.strip() != b"active":
        raise Stop("the machine's own switch-off timer is not running, so nothing was sent")
    try:
        with tar(pack) as t:
            sent = ssh(s, address, known, f"umask 077 && rm -rf {THERE} && mkdir {THERE} && tar -C {THERE} -xf - && cd {THERE} && sha256sum -c --quiet SHA256SUMS", min(600, left()), stdin=t.stdout)
        if sent.returncode:
            raise Stop("the sound did not arrive whole")
        say("Sent. The teacher is starting")
        done = ssh(s, address, known, f"bash {THERE}/run.sh {s['weights']} {s['env']} {' '.join(s.get('mounts', ['/mnt/shared']))}", left() - 240)
        if done.returncode:
            fault = FAULT.search(done.stdout or b"")
            raise Stop(f"the teacher did not finish (step {done.returncode}, see server/run.sh)" + (f": {fault[1].decode()}" if fault else ""))
        got = ssh(s, address, known, f"cat {THERE}/texts.jsonl && sha256sum < {THERE}/texts.jsonl | cut -c1-64", 120).stdout.decode("utf-8", "replace")
        body, _, check = got.rstrip("\n").rpartition("\n")
        if hashlib.sha256((body + "\n").encode()).hexdigest() != check:
            raise Stop("the texts did not come back whole")
        rows = [json.loads(line) for line in body.splitlines()]
        for folder in then({r["id"]: r for r in rows[1:]}, rows[0]["version"]):
            try:
                train(s, address, known, folder, left, say)
            except Stop as e:
                say(f"No candidate, {e}. The lessons are kept")
    finally:
        # [v]llm finds the teacher's server, but not this command itself: that would stop it before it deletes anything
        gone = ssh(s, address, known, f"pkill -f '[v]llm serve'; pkill -f '[t]each/small.py'; pkill -f '[t]each/learn.py'; sleep 1; rm -rf {THERE}; test ! -e {THERE} && echo gone", 60).stdout.strip() == b"gone"
        say("Sound and texts on the machine: deleted, checked" if gone else "Sound and texts on the machine: not confirmed deleted; they were only in its memory, which switching off clears")


def texts(s, limits, pack, book, keep, today, then, say, sleep=time.sleep):
    """Tries the machines in the order of config.json (the cheapest first), within the limits. Writes the money book before spending."""
    ready(s)
    for f in ("server/run.sh", *(("server/small.py", "rules.py") if (pack / "small.json").exists() else ("server/ask.py",))):
        shutil.copyfile(HERE / f, pack / Path(f).name)
    files = sorted(p for p in pack.rglob("*") if p.is_file())
    (pack / "SHA256SUMS").write_text("".join(f"{hashlib.sha256(p.read_bytes()).hexdigest()}  {p.relative_to(pack)}\n" for p in files))
    allowed, why = s.get("minutes", 45), []
    fixed = disk(s) * max(1, sum(find(s, m)[1] != "GONE" for m in s["machines"]))
    for m in s["machines"]:
        hour = price(s, m)
        worst = hour * (allowed + 5) / 60 if hour else None
        no = rules.may_spend(book, today, worst, limits, fixed)
        if no:
            why.append(no)
            continue
        i, state, _ = find(s, m)
        if state not in ("STOPPED", "GONE"):
            raise Stop(f"our machine is {state} before the run; it was " + ("switched off" if switch_off(s, m, sleep) else "NOT switched off, look at once") + ", try again later")
        row = {"day": today.isoformat(), "cost": round(worst, 2), "minutes": allowed, "machine": m["platform"], "spot": bool(m.get("spot")), "hour": hour}
        book.append(row)
        keep()          # the worst case is in the book before the machine exists
        begin = time.time()
        off = False
        with tempfile.TemporaryDirectory() as d:
            try:
                asked = nebius(s, "compute", "instance", "start", "--id", i, timeout=600) if i else nebius(s, "compute", "instance", "create", json.dumps(describe(s, m)), timeout=600)
                if asked is not None:
                    say(f"A machine is on (${hour:.2f} an hour, {'spot' if m.get('spot') else 'regular'})")
                    return work(s, m, pack, Path(d) / "known", begin + allowed * 60, then, say, sleep)
                why.append("no room for this card now")
            finally:
                off = switch_off(s, m, sleep)
                if off:
                    row["minutes"] = max(.1, round((time.time() - begin) / 60, 1)) if asked is not None else 0     # 0 means there was no machine
                    row["cost"] = round(hour * row["minutes"] / 60, 2)
                    say(f"The machine is off. Cost about ${row['cost']:.2f}")
                else:
                    say(f"THE MACHINE MAY STILL BE ON. It switches itself off {allowed} minutes after its start; look at once")
                keep()
    raise Stop("no run today: " + "; ".join(dict.fromkeys(why)))
