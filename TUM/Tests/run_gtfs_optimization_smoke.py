#!/usr/bin/env python3
"""Small read-only production smoke; no imports, admin changes or load test."""
import argparse
import json
import time
import urllib.parse
import urllib.request
from pathlib import Path

parser = argparse.ArgumentParser()
parser.add_argument("--base", default="https://gtfs.busconnect.fr")
parser.add_argument("--output", type=Path)
args = parser.parse_args()
observations = []


def get(endpoint, query=()):
    url = args.base.rstrip("/") + endpoint
    if query:
        url += "?" + urllib.parse.urlencode(query)
    started = time.monotonic()
    request = urllib.request.Request(url, headers={"Accept": "application/json"})
    with urllib.request.urlopen(request, timeout=120) as response:
        raw = response.read(8 * 1024 * 1024 + 1)
        assert len(raw) <= 8 * 1024 * 1024
        assert response.status == 200
        assert response.headers.get("Cache-Control") == "no-store"
        observations.append({"endpoint": endpoint, "responseBytes": len(raw),
                             "elapsedSeconds": round(time.monotonic() - started, 3)})
    body = json.loads(raw)
    assert "sourceUrl" not in body
    return body


catalogue = get("/v1/networks")
network = next(row for row in catalogue["networks"] if row["networkId"] == "STAR")
version = network["version"]
prefix = "/v1/networks/STAR/"
pin = [("version", version)]


def pinned(endpoint, query=()):
    body = get(prefix + endpoint, list(query) + pin)
    assert body["networkId"] == "STAR" and body["version"] == version
    return body


routes = pinned("routes", [("limit", 1000)])
route = next(row for row in routes["items"] if row["route_short_name"] == "C1")
# Select a course from the current publication's service range instead of
# assuming that a historical trip ID survives the operator's next update.
day = network.get("serviceStart") or "2026-10-05"
if len(day) == 8 and day.isdigit():
    day = f"{day[:4]}-{day[4:6]}-{day[6:]}"
trip_list = pinned("trips", [("route_id", route["route_id"]), ("service_date", day), ("limit", 1000)])
assert trip_list["items"], "C1 has no course on the selected service day"
trip = max(trip_list["items"], key=lambda row: row.get("trip_id", ""))
detail = pinned("trip", [("trip_id", trip["trip_id"])])
ids = sorted({row["stop_id"] for row in detail["stopTimes"]})
assert 0 < len(ids) <= 100
assert all(row.get("stop_desc") for row in detail["stopTimes"])
batch = pinned("stop-routes-batch", [("stop_id", stop) for stop in ids] + [("limit", 1000)])
assert {row["stop_id"] for row in batch["items"]} == set(ids)
assert batch["hasMore"] is False
assert all(any(line["route_id"] == route["route_id"] for line in group["routes"]) for group in batch["items"])
# The older endpoint remains compatible with already-distributed clients.
single = pinned("stop-routes", [("stop_id", ids[0]), ("limit", 1000)])
group = next(row for row in batch["items"] if row["stop_id"] == ids[0])
assert {row["route_id"] for row in group["routes"]} == {row["route_id"] for row in single["items"]}
bounds = pinned("stop-bounds")
assert bounds["count"] > 0
for stop in detail["stopTimes"]:
    assert bounds["minLat"] <= stop["stop_lat"] <= bounds["maxLat"]
    assert bounds["minLon"] <= stop["stop_lon"] <= bounds["maxLon"]
search = pinned("stop-search", [("query", "republique rennes"), ("mode", "map"), ("limit", 200)])
assert 0 < len(search["items"]) <= 200
assert all("rennes" in (row.get("stop_desc") or "").lower() for row in search["items"])
# A repeated immutable query must return identical content through the cache.
assert batch == pinned("stop-routes-batch", [("stop_id", stop) for stop in ids] + [("limit", 1000)])
result = {
    "baseURL": args.base, "status": "PASS", "networkId": "STAR", "version": version,
    "routeId": route["route_id"], "tripId": trip["trip_id"], "serviceDate": day,
    "batchStopCount": len(ids), "associationCount": sum(len(row["routes"]) for row in batch["items"]),
    "boundsStopCount": bounds["count"], "searchResults": len(search["items"]), "requests": observations,
    "limitations": ["Read-only functional smoke, not a concurrent-user or billing benchmark",
                    "Cache identity is checked; this does not prove requests reached different server processes"]
}
if args.output:
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n")
print(json.dumps({key: value for key, value in result.items() if key != "requests"}, ensure_ascii=False, indent=2))
