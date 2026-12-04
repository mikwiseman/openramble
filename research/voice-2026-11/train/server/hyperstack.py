#!/usr/bin/env python3
"""Rent and return the training machine on Hyperstack, from this Mac.

    python3 server/hyperstack.py credit                 the balance, which is the hard limit on spending
    python3 server/hyperstack.py stock                  where the cards we use are free now
    python3 server/hyperstack.py up [--flavor n3-H100x1] [--region REGION] [--max-hours 4]
    python3 server/hyperstack.py status                 the machine this Mac started, its address and its cost so far
    python3 server/hyperstack.py copy                   bring the results and logs back to this Mac
    python3 server/hyperstack.py down [--force]         copy, then delete it, wait until it is gone, print what it cost
    python3 server/hyperstack.py guard                  wait until --max-hours after `up`, then copy and delete
                                                        (run it in the background under `caffeinate -i`, so the Mac stays awake)

The API key is read from the environment (HYPERSTACK_API_KEY) or from the file
~/.openramble/hyperstack.key. It is sent only to Hyperstack's API, and it is never printed or
written anywhere else. `--dry-run` prints each request without sending it.

`up` makes the environment and the key pair when they are missing (the public half of
~/.ssh/openramble_train_ed25519, made on first use), starts one machine with Ubuntu 22.04 and
CUDA 12, opens only port 22, waits until it is ACTIVE with a public address, and writes
$TRAIN_ROOT/server/hyperstack-vm.json. Billing starts when the machine is ACTIVE and ends when it
is deleted, so every session ends with `down`. A machine this Mac did not start is never touched.
Deleting wipes the machine's disks, so `down` first copies $TRAIN_ROOT/server (results, not
checkpoints), the trial records and the logs to ~/.openramble/voice/server-results/<date>-<id>/.
If the copy fails, `down` stops unless --force is given; the guard deletes in any case.

The endpoints are Hyperstack's public API, as its reference documents them on 1 December 2026:
https://docs.hyperstack.cloud/docs/api-reference/quickstart/
"""
from __future__ import annotations

import argparse
import json
import os
import subprocess
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path

API = "https://infrahub-api.nexgencloud.com/v1"
KEY_FILE = Path.home() / ".openramble/hyperstack.key"
SSH_KEY = Path.home() / ".ssh/openramble_train_ed25519"
STATE = Path(os.environ.get("TRAIN_ROOT", Path.home() / ".openramble/voice/train")) / "server" / "hyperstack-vm.json"
NAME = "openramble-train"
PRICES = {"n3-H100x1": 2.70, "n3-A100x1": 1.40, "n3-L40x1": 1.00, "n3-A100x1-spot": 1.33, "n3-H100x1-spot": 2.57}      # USD an hour, from /pricebook; `up` prints the API's own price when it gives one
DRY = False


def api_key() -> str:
    key = os.environ.get("HYPERSTACK_API_KEY") or (KEY_FILE.read_text().strip() if KEY_FILE.exists() else "")
    if not key and not DRY:
        raise SystemExit(f"no API key: set HYPERSTACK_API_KEY or put the key in {KEY_FILE} (chmod 600)")
    return key


def call(method: str, path: str, body: dict | None = None) -> dict:
    if DRY:
        print(f"{method} {API}{path}" + (f"\n  {json.dumps(body)}" if body else ""))
        return {}
    data = json.dumps(body).encode() if body is not None else None
    request = urllib.request.Request(API + path, data=data, method=method,
                                     headers={"api_key": api_key(), "Accept": "application/json", "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(request, timeout=60) as response:
            return json.loads(response.read() or b"{}")
    except urllib.error.HTTPError as error:
        text = error.read().decode("utf-8", "replace")[:400]
        raise SystemExit(f"{method} {path}: HTTP {error.code}: {text}")


def credit() -> float | None:
    answer = call("GET", "/billing/user-credit/credit")
    data = answer.get("data") or {}
    value = data.get("credit")
    return float(value) if value is not None else None


def flavors(region: str | None = None) -> list[dict]:
    rows = []
    for group in call("GET", "/core/flavors" + (f"?region={region}" if region else "")).get("data") or []:
        for flavor in group.get("flavors") or []:
            rows.append({**flavor, "region_name": flavor.get("region_name") or group.get("region_name"), "gpu": flavor.get("gpu") or group.get("gpu")})
    return rows


def free_regions(flavor: str) -> list[dict]:
    return [f for f in flavors() if f.get("name") == flavor and f.get("stock_available", True)]


def image_for(region: str) -> str:
    names = []
    for group in call("GET", f"/core/images?region={region}").get("images") or []:
        for image in group.get("images") or []:
            names.append(image.get("name") or "")
    wanted = sorted(n for n in names if "Ubuntu Server 22.04" in n and "CUDA 12" in n)
    wanted = [n for n in wanted if "Docker" not in n] or wanted      # the plain image: we run no containers
    if not wanted:
        raise SystemExit(f"no Ubuntu 22.04 image with CUDA 12 in {region}: {sorted(names)[:12]}")
    return wanted[-1]


def ensure_environment(region: str) -> str:
    name = f"{NAME}-{region.lower()}"
    existing = [e.get("name") for e in call("GET", "/core/environments").get("environments") or []]
    if name not in existing:
        call("POST", "/core/environments", {"name": name, "region": region})
    return name


def ensure_keypair(environment: str) -> str:
    if not SSH_KEY.exists() and not DRY:
        subprocess.run(["ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-C", NAME, "-f", str(SSH_KEY)], check=True)
    name = f"{NAME}-{environment.rsplit('-', 2)[-2]}-{environment.rsplit('-', 1)[-1]}" if environment.count("-") >= 3 else NAME
    pairs = call("GET", "/core/keypairs").get("keypairs") or []
    if not any(p.get("name") == name and (p.get("environment") or {}).get("name", environment) == environment for p in pairs):
        public = SSH_KEY.with_suffix(".pub").read_text().strip() if not DRY else "ssh-ed25519 ..."
        call("POST", "/core/keypairs", {"name": name, "environment_name": environment, "public_key": public})
    return name


def state() -> dict:
    return json.loads(STATE.read_text()) if STATE.exists() else {}


def machine(vm_id: int) -> dict:
    return call("GET", f"/core/virtual-machines/{vm_id}").get("instance") or {}


def cost(record: dict) -> tuple[float, float]:
    hours = (time.time() - record["active_at"]) / 3600 if record.get("active_at") else 0.0
    return hours, hours * record.get("usd_per_hour", 0.0)


def up(args) -> int:
    if state().get("id"):
        raise SystemExit(f"a machine is already recorded in {STATE}: run `status` or `down` first")
    balance = credit()
    price = PRICES.get(args.flavor, 0.0)
    if not DRY and (balance is None or balance < price * args.max_hours):
        raise SystemExit(f"the balance is {balance} USD, and {args.max_hours} h of {args.flavor} cost {price * args.max_hours:.2f} USD")
    free = free_regions(args.flavor) if not args.region else [f for f in flavors(args.region) if f.get("name") == args.flavor]
    if not free and not DRY:
        raise SystemExit(f"{args.flavor} is not free in any region now: try `stock`, or another --flavor")
    region = args.region or (free[0]["region_name"] if free else "CANADA-1")
    environment = ensure_environment(region)
    key_name = ensure_keypair(environment)
    image = image_for(region) if not DRY else "Ubuntu Server 22.04 LTS R535 CUDA 12.2"
    body = {"name": NAME, "environment_name": environment, "image_name": image, "flavor_name": args.flavor, "key_name": key_name,
            "count": 1, "assign_floating_ip": True,
            "security_rules": [{"direction": "ingress", "protocol": "tcp", "port_range_min": 22, "port_range_max": 22,
                                "ethertype": "IPv4", "remote_ip_prefix": "0.0.0.0/0"}]}
    answer = call("POST", "/core/virtual-machines", body)
    if DRY:
        return 0
    vm_id = answer["instances"][0]["id"]
    record = {"id": vm_id, "name": NAME, "flavor": args.flavor, "region": region, "environment": environment, "image": image,
              "usd_per_hour": price, "max_hours": args.max_hours, "requested_at": time.time(), "balance_before": balance}
    STATE.parent.mkdir(parents=True, exist_ok=True)
    STATE.write_text(json.dumps(record, indent=1) + "\n")
    print(f"machine {vm_id}: {args.flavor} in {region}, image {image}; waiting until it is ACTIVE", flush=True)
    deadline = time.time() + 30 * 60
    while time.time() < deadline:
        instance = machine(vm_id)
        if instance.get("status") == "ACTIVE" and instance.get("floating_ip"):
            record.update(active_at=time.time(), host=f"ubuntu@{instance['floating_ip']}", ip=instance["floating_ip"])
            STATE.write_text(json.dumps(record, indent=1) + "\n")
            print(f"ACTIVE: ssh -i {SSH_KEY} {record['host']}")
            return 0
        if instance.get("status") in ("ERROR", "FAILED"):
            break
        time.sleep(15)
    print(f"the machine did not become ACTIVE (last status {instance.get('status')}): deleting it", file=sys.stderr)
    return down(args)


def status(args) -> int:
    record = state()
    if not record.get("id"):
        print("no machine is recorded")
        return 0
    instance = machine(record["id"])
    hours, usd = cost(record)
    print(json.dumps({"id": record["id"], "status": instance.get("status"), "host": record.get("host"), "flavor": record["flavor"],
                      "region": record["region"], "hours_active": round(hours, 2), "usd_so_far": round(usd, 2), "credit": credit()}, indent=1))
    return 0


def copy(args) -> int:
    """The results and logs, to this Mac. Checkpoints stay: they are large, and a run that needs them copies them itself."""
    record = state()
    if not record.get("host"):
        print("no machine with an address is recorded")
        return 1
    target = Path.home() / ".openramble/voice/server-results" / f"{time.strftime('%Y-%m-%d')}-{record['id']}"
    target.mkdir(parents=True, exist_ok=True)
    shell = f"ssh -i {SSH_KEY} -o BatchMode=yes -o ConnectTimeout=20 -o StrictHostKeyChecking=accept-new"
    host, failed = record["host"], 0
    jobs = [([f"{host}:.openramble/voice/train/server/"], target / "server", ["--exclude", "*.pt", "--exclude", "*.gguf", "--exclude", "*.safetensors"]),
            ([f"{host}:stage1.status", f"{host}:stage1.log", f"{host}:setup.log", f"{host}:stage1-*.log"], target / "logs", []),
            ([f"{host}:Documents/Code/openramble/research/voice-2026-11/train/results/"], target / "train-results", [])]
    for sources, where, options in jobs:
        where.mkdir(parents=True, exist_ok=True)
        done = subprocess.run(["rsync", "-a", "-e", shell, *options, *sources, f"{where}/"], capture_output=True, text=True)
        if done.returncode not in (0, 23):      # 23: a source that is not there yet, such as a log of a step not reached
            failed += 1
            print(f"copy of {where.name} failed: {done.stderr.strip()[-200:]}", file=sys.stderr)
    print(f"copied to {target}" + (f" ({failed} parts failed)" if failed else ""))
    return 1 if failed else 0


def down(args) -> int:
    record = state()
    if not record.get("id"):
        print("no machine is recorded")
        return 0
    if record.get("host") and not DRY and not getattr(args, "no_copy", False):
        if copy(args) != 0 and not getattr(args, "force", False):
            raise SystemExit("the copy failed, so the machine is NOT deleted: fix it, or run `down --force`")
    hours, usd = cost(record)
    call("DELETE", f"/core/virtual-machines/{record['id']}")
    deadline = time.time() + 15 * 60
    gone = False
    while time.time() < deadline and not DRY:
        ids = [i.get("id") for i in call("GET", "/core/virtual-machines").get("instances") or []]
        if record["id"] not in ids:
            gone = True
            break
        time.sleep(10)
    if not gone and not DRY:
        raise SystemExit(f"machine {record['id']} is still listed after 15 minutes: delete it in the console, under Virtual Machines")
    finished = STATE.with_name(f"hyperstack-vm-{record['id']}.done.json")
    record.update(deleted_at=time.time(), hours_active=round(hours, 3), usd=round(usd, 2), balance_after=credit())
    finished.write_text(json.dumps(record, indent=1) + "\n")
    STATE.unlink()
    print(f"deleted machine {record['id']}: {hours:.2f} h active, about {usd:.2f} USD; the balance is {record['balance_after']} USD")
    return 0


def guard(args) -> int:
    record = state()
    if not record.get("id"):
        return 0
    end = record.get("active_at", record["requested_at"]) + record["max_hours"] * 3600
    while time.time() < end:
        time.sleep(60)
        if not state().get("id"):
            return 0
    print(f"{record['max_hours']} hours are over: copying the results and deleting the machine", flush=True)
    args.force = True
    return down(args)


def main() -> int:
    global DRY
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("command", choices=["credit", "stock", "up", "status", "copy", "down", "guard"])
    parser.add_argument("--flavor", default="n3-H100x1")
    parser.add_argument("--region")
    parser.add_argument("--max-hours", type=float, default=4.0)
    parser.add_argument("--dry-run", action="store_true")
    parser.add_argument("--force", action="store_true", help="down: delete even when the copy failed")
    parser.add_argument("--no-copy", action="store_true", help="down: delete without copying")
    args = parser.parse_args()
    DRY = args.dry_run
    if args.command == "credit":
        print(f"{credit()} USD")
        return 0
    if args.command == "stock":
        for flavor in sorted(flavors(), key=lambda f: (f.get("name") or "", f.get("region_name") or "")):
            if flavor.get("name") in PRICES:
                print(f"{flavor['name']:12s} {flavor.get('region_name'):10s} free: {flavor.get('stock_available')}  "
                      f"disk {flavor.get('disk')} GB, ephemeral {flavor.get('ephemeral')} GB, ram {flavor.get('ram')} GB, cpu {flavor.get('cpu')}")
        return 0
    return {"up": up, "status": status, "copy": copy, "down": down, "guard": guard}[args.command](args)


if __name__ == "__main__":
    raise SystemExit(main())
