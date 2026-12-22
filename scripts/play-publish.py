#!/usr/bin/env python3
"""Publishes OpenRamble's signed AAB, listing text, and graphics via Google Play Developer API v3.

Requires:
  - ~/.google-play/service-account.json (with Release Manager permission on is.waiwai.dictation)
  - The app `is.waiwai.dictation` already created once in Google Play Console
    (Play API cannot create a brand-new app record from scratch).

Usage:
  python3 scripts/play-publish.py --track internal|alpha|production [--draft] [--skip-listing] [--validate-only]
"""
from __future__ import annotations

import argparse
import json
import os
import pathlib
import re
import struct
import sys
import urllib.error
import urllib.request

ROOT = pathlib.Path(__file__).resolve().parent.parent
STORE = ROOT / "apps/android/store"
AAB = ROOT / "apps/android/app/build/outputs/bundle/release/app-release.aab"
SA_PATH = pathlib.Path(os.path.expanduser("~/.google-play/service-account.json"))
BASE = "https://androidpublisher.googleapis.com/androidpublisher/v3/applications"
UPLOAD_BASE = "https://androidpublisher.googleapis.com/upload/androidpublisher/v3/applications"


def check_store(listing: dict, skip_listing: bool) -> None:
    """Stops before the upload when Google Play would refuse the texts or the pictures."""
    wrong = []
    limits = {"releaseNotesEnUs": 500}
    if not skip_listing:
        limits |= {"title": 30, "shortDescription": 80, "fullDescription": 4000}
    for name, limit in limits.items():
        if len(listing[name]) > limit:
            wrong.append(f"{name} has {len(listing[name])} characters, the limit is {limit}")
    shots = [] if skip_listing else sorted((STORE / "screenshots").glob("*.png"))
    if not skip_listing and not 2 <= len(shots) <= 8:
        wrong.append(f"{len(shots)} screenshots, Google Play takes 2 to 8")
    for shot in shots:
        width, height = struct.unpack(">II", shot.read_bytes()[16:24])
        if min(width, height) < 320 or max(width, height) > min(3840, 2.3 * min(width, height)):
            wrong.append(f"{shot.name} is {width}x{height}: no side under 320 or over 3840, none more than 2.3 times the other")
    if wrong:
        raise SystemExit("Google Play would refuse this:\n  " + "\n  ".join(wrong))


def get_token() -> str:
    from google.auth.transport.requests import Request
    from google.oauth2 import service_account

    creds = service_account.Credentials.from_service_account_file(
        str(SA_PATH),
        scopes=["https://www.googleapis.com/auth/androidpublisher"],
    )
    creds.refresh(Request())
    return creds.token


def api_json(method: str, url: str, token: str, payload: dict | None = None) -> dict:
    data = json.dumps(payload).encode("utf-8") if payload is not None else None
    headers = {"Authorization": f"Bearer {token}"}
    if data is not None:
        headers["Content-Type"] = "application/json; charset=utf-8"
    req = urllib.request.Request(url, data=data, method=method, headers=headers)
    try:
        with urllib.request.urlopen(req) as resp:
            raw = resp.read().decode("utf-8")
            return json.loads(raw) if raw else {}
    except urllib.error.HTTPError as e:
        body = e.read().decode("utf-8", errors="replace")
        raise RuntimeError(f"{method} {url} -> HTTP {e.code}: {body}") from e


def api_upload(url: str, token: str, file_path: pathlib.Path, content_type: str) -> dict:
    raw = file_path.read_bytes()
    req = urllib.request.Request(
        url,
        data=raw,
        method="POST",
        headers={
            "Authorization": f"Bearer {token}",
            "Content-Type": content_type,
        },
    )
    try:
        with urllib.request.urlopen(req, timeout=300) as resp:
            body = resp.read().decode("utf-8")
            return json.loads(body) if body else {}
    except urllib.error.HTTPError as e:
        body = e.read().decode("utf-8", errors="replace")
        raise RuntimeError(f"UPLOAD {url} ({file_path.name}) -> HTTP {e.code}: {body}") from e


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--track", default="production", choices=["internal", "alpha", "beta", "production"])
    parser.add_argument("--draft", action="store_true", help="Upload release as draft instead of completed")
    parser.add_argument("--skip-listing", action="store_true", help="Do not overwrite store listing or graphics")
    parser.add_argument("--version-name", default=None, help="Release display version (default: from build.gradle.kts)")
    parser.add_argument("--validate-only", action="store_true", help="Validate edit without committing")
    args = parser.parse_args()

    version_name = args.version_name
    if not version_name:
        gradle_text = (ROOT / "apps/android/app/build.gradle.kts").read_text(encoding="utf-8")
        m = re.search(r'openrambleVersionName[^\n]*\?:\s*"([^"]+)"', gradle_text)
        version_name = m.group(1) if m else "1.0.0"

    listing = json.loads((STORE / "listing.json").read_text())
    pkg = listing["packageName"]
    check_store(listing, args.skip_listing)
    if not AAB.exists():
        raise SystemExit(f"Missing signed AAB: {AAB}. Run ./scripts/build-android-release.sh first.")

    token = get_token()
    edit = api_json("POST", f"{BASE}/{pkg}/edits", token, {})
    edit_id = edit["id"]
    print(f"Opened Play edit {edit_id} for {pkg}")

    try:
        # 1. Upload signed AAB
        print(f"Uploading {AAB.name} ({AAB.stat().st_size / 1_000_000:.1f} MB)...")
        bundle = api_upload(
            f"{UPLOAD_BASE}/{pkg}/edits/{edit_id}/bundles?uploadType=media",
            token,
            AAB,
            "application/octet-stream",
        )
        version_code = bundle["versionCode"]
        print(f"  ✓ Bundle uploaded: versionCode={version_code}, sha256={bundle.get('sha256', '')[:12]}...")

        # 2. Update release track
        status = "draft" if args.draft else "completed"
        release_body = {
            "track": args.track,
            "releases": [
                {
                    "name": f"{version_name} ({version_code})",
                    "versionCodes": [str(version_code)],
                    "status": status,
                    "releaseNotes": [
                        {"language": "en-US", "text": listing["releaseNotesEnUs"]},
                    ],
                }
            ],
        }
        api_json("PUT", f"{BASE}/{pkg}/edits/{edit_id}/tracks/{args.track}", token, release_body)
        print(f"  ✓ Assigned versionCode {version_code} to track '{args.track}' (status={status})")

        # 3. Update app details, en-US store listing text, and graphics
        if not args.skip_listing:
            api_json(
                "PATCH",
                f"{BASE}/{pkg}/edits/{edit_id}/details",
                token,
                {
                    "defaultLanguage": "en-US",
                    "contactEmail": listing["contactEmail"],
                    "contactWebsite": listing["websiteUrl"],
                },
            )
            api_json(
                "PUT",
                f"{BASE}/{pkg}/edits/{edit_id}/listings/en-US",
                token,
                {
                    "language": "en-US",
                    "title": listing["title"],
                    "shortDescription": listing["shortDescription"],
                    "fullDescription": listing["fullDescription"],
                },
            )
            print("  ✓ Updated en-US store listing copy & contact details")

            # Icon & feature graphic
            api_upload(
                f"{UPLOAD_BASE}/{pkg}/edits/{edit_id}/listings/en-US/icon?uploadType=media",
                token,
                STORE / "play-icon-512.png",
                "image/png",
            )
            api_upload(
                f"{UPLOAD_BASE}/{pkg}/edits/{edit_id}/listings/en-US/featureGraphic?uploadType=media",
                token,
                STORE / "feature-graphic-1024x500.png",
                "image/png",
            )
            print("  ✓ Uploaded 512px icon and 1024x500 feature graphic")

            # Phone screenshots
            api_json(
                "DELETE",
                f"{BASE}/{pkg}/edits/{edit_id}/listings/en-US/phoneScreenshots",
                token,
            )
            shots = sorted((STORE / "screenshots").glob("*.png"))
            for shot in shots:
                api_upload(
                    f"{UPLOAD_BASE}/{pkg}/edits/{edit_id}/listings/en-US/phoneScreenshots?uploadType=media",
                    token,
                    shot,
                    "image/png",
                )
            print(f"  ✓ Uploaded {len(shots)} phone screenshots")

        if args.validate_only:
            api_json("POST", f"{BASE}/{pkg}/edits/{edit_id}:validate", token, {})
            print("✓ Play edit validated cleanly (not committed).")
        else:
            api_json("POST", f"{BASE}/{pkg}/edits/{edit_id}:commit", token, {})
            print(f"✓ Play edit committed to '{args.track}'!")
        return 0
    except Exception:
        try:
            api_json("DELETE", f"{BASE}/{pkg}/edits/{edit_id}", token)
        except Exception:
            pass
        raise


if __name__ == "__main__":
    raise SystemExit(main())
