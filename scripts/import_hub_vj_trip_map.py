#!/usr/bin/env python3
"""
Import offre Cityway HUB (PT_TH_OFFER_*_hub_*) → cityway_vj_trip_map.

Mapping exact (TOHM / réseaux Cityway HUB) :
  COURSE.Numero / IDCO     = VJourneyId Server R
  COURSE_OPERATION.Code op = trip_id GTFS
  COURSE_DATE              = jours de circulation
  COURSE.Sens (1/2)        = direction_id GTFS (0/1)
  COURSE.Ligne             = route_id
  COURSE.Heure (sec)       = departure_mins

Usage :
  python3 scripts/import_hub_vj_trip_map.py \\
    --hub /chemin/PT_TH_OFFER_TOHM_hub_… \\
    --network-id TOHM \\
    --out /tmp/cityway_vj_trip_map_tohm.csv

Puis upsert BDD (service role) :
  python3 scripts/import_hub_vj_trip_map.py ... --upsert \\
    --supabase-url \"$SUPABASE_URL\" \\
    --service-key \"$SB_SERVICE_KEY\"
"""

from __future__ import annotations

import argparse
import csv
import json
import sys
import urllib.error
import urllib.request
from collections import defaultdict
from datetime import datetime
from pathlib import Path


def read_hub_csv(path: Path) -> list[dict[str, str]]:
    # HUB = `;` + éventuel latin-1 / cp1252.
    raw = path.read_bytes()
    for enc in ("utf-8-sig", "cp1252", "latin-1"):
        try:
            text = raw.decode(enc)
            break
        except UnicodeDecodeError:
            continue
    else:
        text = raw.decode("utf-8", errors="replace")
    # Normalise les en-têtes (accents / BOM).
    reader = csv.DictReader(text.splitlines(), delimiter=";")
    rows = []
    for row in reader:
        clean = {
            (k or "").strip().lstrip("\ufeff"): (v or "").strip()
            for k, v in row.items()
            if k is not None
        }
        rows.append(clean)
    return rows


def parse_fr_date(raw: str) -> str | None:
    raw = raw.strip()
    if not raw:
        return None
    for fmt in ("%d/%m/%Y", "%Y-%m-%d"):
        try:
            return datetime.strptime(raw, fmt).date().isoformat()
        except ValueError:
            continue
    return None


def find_col(row: dict[str, str], *candidates: str) -> str:
    keys = {k.lower(): k for k in row}
    for cand in candidates:
        if cand.lower() in keys:
            return row[keys[cand.lower()]]
    # Fuzzy contains
    for cand in candidates:
        for lk, orig in keys.items():
            if cand.lower() in lk.replace(" ", ""):
                return row[orig]
    return ""


def build_rows(hub: Path, network_id: str) -> list[dict]:
    course_path = hub / "COURSE.TXT"
    op_path = hub / "COURSE_OPERATION.TXT"
    date_path = hub / "COURSE_DATE.TXT"
    for p in (course_path, op_path, date_path):
        if not p.exists():
            raise SystemExit(f"Fichier manquant : {p}")

    courses = read_hub_csv(course_path)
    operations = read_hub_csv(op_path)
    dates = read_hub_csv(date_path)

    # Numero de course → Code opération (= trip_id GTFS)
    op_by_course: dict[str, str] = {}
    for row in operations:
        course = find_col(row, "Numero de course", "Numero", "Numéro de course")
        code = find_col(row, "Code opération", "Code operation", "Code opÃ©ration")
        if course and code:
            op_by_course[course] = code

    # Numero → métadonnées COURSE
    meta: dict[str, dict] = {}
    for row in courses:
        numero = find_col(row, "Numero", "Numéro", "IDCO")
        if not numero:
            continue
        sens_raw = find_col(row, "Sens")
        try:
            sens = int(sens_raw)
            direction_id = max(0, sens - 1) if sens in (1, 2) else None
        except ValueError:
            direction_id = None
        heure = find_col(row, "Heure")
        try:
            departure_mins = int(heure) // 60
        except ValueError:
            departure_mins = None
        meta[numero] = {
            "route_id": find_col(row, "Ligne") or None,
            "direction_id": direction_id,
            "departure_mins": departure_mins,
            "trip_id": op_by_course.get(numero),
        }

    # COURSE_DATE : expansion jours
    dates_by_course: dict[str, list[str]] = defaultdict(list)
    for row in dates:
        numero = find_col(row, "Numero", "Numéro")
        day = parse_fr_date(find_col(row, "Date"))
        if numero and day:
            dates_by_course[numero].append(day)

    out: list[dict] = []
    missing_op = 0
    missing_dates = 0
    for numero, info in meta.items():
        trip_id = info["trip_id"]
        if not trip_id:
            missing_op += 1
            continue
        try:
            v_journey_id = int(numero)
        except ValueError:
            continue
        service_dates = dates_by_course.get(numero) or []
        if not service_dates:
            missing_dates += 1
            continue
        for service_date in service_dates:
            out.append(
                {
                    "network_id": network_id,
                    "service_date": service_date,
                    "v_journey_id": v_journey_id,
                    "trip_id": trip_id,
                    "route_id": info["route_id"],
                    "direction_id": info["direction_id"],
                    "cityway_line_id": None,
                    "departure_mins": info["departure_mins"],
                }
            )

    print(
        f"courses={len(meta)} ops={len(op_by_course)} "
        f"rows={len(out)} missing_op={missing_op} missing_dates={missing_dates}",
        file=sys.stderr,
    )
    return out


def write_csv(rows: list[dict], path: Path) -> None:
    fields = [
        "network_id",
        "service_date",
        "v_journey_id",
        "trip_id",
        "route_id",
        "direction_id",
        "cityway_line_id",
        "departure_mins",
    ]
    with path.open("w", newline="", encoding="utf-8") as f:
        w = csv.DictWriter(f, fieldnames=fields)
        w.writeheader()
        for row in rows:
            w.writerow(row)
    print(f"CSV écrit : {path} ({len(rows)} lignes)", file=sys.stderr)


def upsert_supabase(
    rows: list[dict],
    supabase_url: str,
    service_key: str,
    batch_size: int = 500,
) -> None:
    base = supabase_url.rstrip("/") + "/rest/v1/cityway_vj_trip_map"
    headers = {
        "apikey": service_key,
        "Authorization": f"Bearer {service_key}",
        "Content-Type": "application/json",
        "Prefer": "resolution=merge-duplicates,return=minimal",
    }
    # PostgREST upsert on PK
    url = base + "?on_conflict=network_id,service_date,v_journey_id"
    total = len(rows)
    for i in range(0, total, batch_size):
        chunk = rows[i : i + batch_size]
        # JSON nulls OK ; drop None cityway_line_id keys optional
        payload = json.dumps(chunk).encode("utf-8")
        req = urllib.request.Request(url, data=payload, headers=headers, method="POST")
        try:
            with urllib.request.urlopen(req) as resp:
                if resp.status not in (200, 201):
                    body = resp.read().decode("utf-8", errors="replace")
                    raise SystemExit(f"HTTP {resp.status}: {body}")
        except urllib.error.HTTPError as e:
            body = e.read().decode("utf-8", errors="replace")
            raise SystemExit(f"HTTP {e.code}: {body}") from e
        print(f"upsert {min(i + batch_size, total)}/{total}", file=sys.stderr)
    print("Upsert terminé.", file=sys.stderr)


def main() -> None:
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--hub", required=True, type=Path, help="Dossier PT_TH_OFFER_*_hub_*")
    p.add_argument("--network-id", required=True, help="ex. TOHM")
    p.add_argument("--out", type=Path, help="CSV de sortie")
    p.add_argument("--upsert", action="store_true", help="Pousse vers Supabase")
    p.add_argument("--supabase-url", default="")
    p.add_argument("--service-key", default="")
    p.add_argument("--batch-size", type=int, default=500)
    args = p.parse_args()

    rows = build_rows(args.hub, args.network_id.strip())
    if not rows:
        raise SystemExit("Aucune ligne à importer.")

    out = args.out or Path(f"/tmp/cityway_vj_trip_map_{args.network_id.lower()}.csv")
    write_csv(rows, out)

    if args.upsert:
        if not args.supabase_url or not args.service_key:
            raise SystemExit("--upsert exige --supabase-url et --service-key")
        upsert_supabase(rows, args.supabase_url, args.service_key, args.batch_size)


if __name__ == "__main__":
    main()
