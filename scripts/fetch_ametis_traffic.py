#!/usr/bin/env python3
"""Extrait l'info trafic Amétis (KEOL) via l'API Instant System.

Source web : https://www.plan.ametis.fr/fr/traffic-infos
API       : https://prod.instant-system.com/InstantCore/v3/networks/80/lines/disruptions

Usage:
  python3 scripts/fetch_ametis_traffic.py
  python3 scripts/fetch_ametis_traffic.py --json
"""

from __future__ import annotations

import argparse
import json
import sys
import urllib.request
from datetime import datetime, timezone

API_URL = (
    "https://prod.instant-system.com/InstantCore/v3/networks/80/lines/disruptions"
)
NETWORK_ID = 80
DISPLAY_NAME = "Amétis (Keolis Amiens)"


def fetch() -> dict:
    req = urllib.request.Request(
        API_URL,
        headers={
            "Accept": "application/json",
            "User-Agent": "BusConnect/scripts",
        },
    )
    with urllib.request.urlopen(req, timeout=20) as resp:
        return json.load(resp)


def parse_dt(value: str | None) -> datetime | None:
    if not value:
        return None
    for fmt in ("%Y-%m-%dT%H:%M:%S%z", "%Y-%m-%dT%H:%M:%S"):
        try:
            return datetime.strptime(value, fmt)
        except ValueError:
            continue
    return None


def status_of(start: str, end: str, now: datetime) -> str:
    s, e = parse_dt(start), parse_dt(end)
    if s is None:
        return "unknown"
    # compare in aware/naive safely
    if s.tzinfo and now.tzinfo is None:
        now = now.replace(tzinfo=timezone.utc).astimezone(s.tzinfo)
    if now < s:
        return "upcoming"
    if e and now > e:
        return "expired"
    return "active"


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--json", action="store_true", help="Dump JSON brut API")
    args = parser.parse_args()

    data = fetch()
    if args.json:
        json.dump(data, sys.stdout, ensure_ascii=False, indent=2)
        print()
        return 0

    disruptions = data.get("disruptions") or []
    now = datetime.now().astimezone()
    print(f"{DISPLAY_NAME} — Instant System network {NETWORK_ID}")
    print(f"API: {API_URL}")
    print(f"Perturbations: {len(disruptions)}\n")

    for d in sorted(disruptions, key=lambda x: x.get("startValidity") or ""):
        lines = sorted(
            {
                (line.get("sName") or "").strip()
                for line in (d.get("lines") or [])
                if (line.get("sName") or "").strip()
            }
        )
        st = status_of(d.get("startValidity", ""), d.get("endValidity", ""), now)
        title = (d.get("title") or "").strip()
        msg = (d.get("message") or "").strip().replace("\n", " ")
        print(f"[{st:8}] {title}")
        print(f"  période : {d.get('startValidity')} → {d.get('endValidity')}")
        print(f"  lignes  : {', '.join(lines) or '—'}")
        if msg:
            print(f"  texte   : {msg[:180]}{'…' if len(msg) > 180 else ''}")
        print()

    active = sum(
        1
        for d in disruptions
        if status_of(d.get("startValidity", ""), d.get("endValidity", ""), now) == "active"
    )
    upcoming = sum(
        1
        for d in disruptions
        if status_of(d.get("startValidity", ""), d.get("endValidity", ""), now) == "upcoming"
    )
    print(f"Résumé: {active} en cours, {upcoming} à venir")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
