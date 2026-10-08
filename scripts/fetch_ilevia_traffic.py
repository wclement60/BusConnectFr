#!/usr/bin/env python3
"""Extrait l'info trafic Ilévia (Lille / MEL) via l'open data GeoServer.

Le site https://www.ilevia.fr/infos-trafic est derrière Cloudflare et ne
expose pas clairement une API publique. En pratique, TransportMEL et
data.gouv pointent vers le même flux MEL :

  https://data.lillemetropole.fr/geoserver/ogc/features/v1/collections/dsp_ilevia:perturbations/items

Champs utiles par feature :
  - identifiant_perturbation
  - type_perturbation
  - message (HTML possible)
  - cible          ex. ILEVIA:LineRef::L8:LOC  (tram = 71)
  - heure_fin_prevue
  - date_modification

Usage:
  python3 scripts/fetch_ilevia_traffic.py
  python3 scripts/fetch_ilevia_traffic.py --json
  python3 scripts/fetch_ilevia_traffic.py --active-only
"""

from __future__ import annotations

import argparse
import json
import re
import sys
import urllib.parse
import urllib.request
from collections import defaultdict
from datetime import datetime, timezone
from html import unescape

API_URL = (
    "https://data.lillemetropole.fr/geoserver/ogc/features/v1/collections/"
    "dsp_ilevia:perturbations/items"
)
TUM_NETWORK_ID = "ILE"
DISPLAY_NAME = "Ilévia (Métropole Européenne de Lille)"

LINE_REF_RE = re.compile(r"LineRef::([^:]+)", re.I)
TAG_RE = re.compile(r"<[^>]+>")
WS_RE = re.compile(r"\s+")


def fetch(limit: int = 500) -> dict:
    qs = urllib.parse.urlencode(
        {
            "f": "application/json",
            "limit": str(limit),
        }
    )
    url = f"{API_URL}?{qs}"
    req = urllib.request.Request(
        url,
        headers={
            "Accept": "application/geo+json, application/json",
            "User-Agent": "BusConnect/scripts",
        },
    )
    with urllib.request.urlopen(req, timeout=30) as resp:
        return json.load(resp)


def strip_html(raw: str) -> str:
    text = unescape(raw or "")
    text = re.sub(r"<br\s*/?>", "\n", text, flags=re.I)
    text = re.sub(r"</p>", "\n", text, flags=re.I)
    text = TAG_RE.sub("", text)
    text = text.replace("►", "•").replace("▶", "•")
    text = WS_RE.sub(" ", text).strip()
    return text


def parse_dt(value: str | None) -> datetime | None:
    if not value:
        return None
    # 2026-07-26T04:00:00.098Z
    try:
        return datetime.fromisoformat(value.replace("Z", "+00:00"))
    except ValueError:
        return None


def extract_lines(cible: str | None) -> list[str]:
    if not cible:
        return []
    lines = []
    for m in LINE_REF_RE.findall(cible):
        code = m.strip()
        if not code:
            continue
        # Tram interne = 71 (doc MEL / data.gouv)
        if code == "71":
            code = "TRAM"
        lines.append(code)
    return lines


def normalize_features(payload: dict) -> list[dict]:
    """Regroupe les features par identifiant_perturbation (1 msg, N lignes)."""
    grouped: dict[str, dict] = {}
    for feat in payload.get("features") or []:
        props = feat.get("properties") or {}
        pid = str(props.get("identifiant_perturbation") or feat.get("id") or "")
        if not pid:
            continue
        lines = extract_lines(props.get("cible"))
        if pid not in grouped:
            grouped[pid] = {
                "id": pid,
                "type": props.get("type_perturbation") or "Information",
                "message": strip_html(str(props.get("message") or "")),
                "message_id": props.get("identifiant_message"),
                "end": props.get("heure_fin_prevue"),
                "updated": props.get("date_modification"),
                "lines": [],
                "targets": [],
            }
        entry = grouped[pid]
        for line in lines:
            if line not in entry["lines"]:
                entry["lines"].append(line)
        cible = props.get("cible")
        if cible and cible not in entry["targets"]:
            entry["targets"].append(cible)
        # garde le message le plus long si variantes
        msg = strip_html(str(props.get("message") or ""))
        if len(msg) > len(entry["message"]):
            entry["message"] = msg
    return sorted(grouped.values(), key=lambda x: (x.get("end") or "", x["id"]))


def is_active(item: dict, now: datetime) -> bool:
    end = parse_dt(item.get("end"))
    if end is None:
        return True
    if end.tzinfo and now.tzinfo is None:
        now = now.replace(tzinfo=timezone.utc)
    return end >= now


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--json", action="store_true", help="Dump JSON normalisé")
    parser.add_argument(
        "--raw",
        action="store_true",
        help="Dump JSON brut GeoServer (features)",
    )
    parser.add_argument(
        "--active-only",
        action="store_true",
        help="Filtre heure_fin_prevue >= maintenant",
    )
    parser.add_argument("--limit", type=int, default=500)
    args = parser.parse_args()

    payload = fetch(limit=args.limit)
    if args.raw:
        json.dump(payload, sys.stdout, ensure_ascii=False, indent=2)
        print()
        return 0

    items = normalize_features(payload)
    now = datetime.now().astimezone()
    if args.active_only:
        items = [i for i in items if is_active(i, now)]

    if args.json:
        json.dump(
            {
                "network_id": TUM_NETWORK_ID,
                "source": "ilevia_mel_geoserver",
                "api": API_URL,
                "count": len(items),
                "disruptions": items,
            },
            sys.stdout,
            ensure_ascii=False,
            indent=2,
        )
        print()
        return 0

    print(f"{DISPLAY_NAME}")
    print(f"TUM network_id: {TUM_NETWORK_ID}")
    print(f"API: {API_URL}")
    print(
        f"Features brutes: {payload.get('numberReturned')}/"
        f"{payload.get('numberMatched')} → "
        f"{len(items)} perturbation(s) unique(s)\n"
    )

    by_line: dict[str, int] = defaultdict(int)
    for item in items:
        for line in item["lines"] or ["?"]:
            by_line[line] += 1

    if by_line:
        top = sorted(by_line.items(), key=lambda x: (-x[1], x[0]))[:12]
        print("Lignes les plus citées:", ", ".join(f"{k}({v})" for k, v in top))
        print()

    for i, item in enumerate(items, 1):
        lines = ", ".join(item["lines"]) if item["lines"] else "?"
        end = item.get("end") or "?"
        msg = item["message"]
        if len(msg) > 220:
            msg = msg[:219].rstrip() + "…"
        print(f"{i:02d}. [{item['type']}] Ligne(s) {lines}")
        print(f"    fin prévue: {end}")
        print(f"    {msg}")
        print(f"    id: {item['id']}")
        print()

    print(
        "Note: le site ilevia.fr/infos-trafic est protégé Cloudflare ; "
        "cette API MEL est la source exploitable (aussi utilisée par transportmel.fr)."
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
