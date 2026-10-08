#!/usr/bin/env python3
"""Compile the official commune GeoJSON.gz into a bounded-read SQLite lookup.

The national FeatureCollection is parsed one feature at a time with Python's
standard JSON decoder. This program does not install anything or make network
requests. It preserves polygon rings; municipality selection happens at runtime.
"""
import argparse
import datetime
import gzip
import hashlib
import json
import math
import os
from pathlib import Path
import re
import sqlite3
import tempfile

SOURCE_URL = "https://etalab-datasets.geo.data.gouv.fr/contours-administratifs/2026/geojson/communes-5m.geojson.gz"
LICENSE = "ODbL-1.0"
MAX_COMPRESSED_BYTES = 120_000_000
MAX_VALUE_CHARACTERS = 64 * 1024 * 1024
MAX_DOCUMENT_CHARACTERS = 1_000_000_000


def digest(path):
    result = hashlib.sha256()
    with path.open("rb") as stream:
        while chunk := stream.read(1024 * 1024):
            result.update(chunk)
    return result.hexdigest()


def unique_object(pairs):
    value = {}
    for key, item in pairs:
        if key in value:
            raise ValueError(f"Duplicate JSON property: {key}")
        value[key] = item
    return value


class JSONStream:
    def __init__(self, stream):
        self.stream = stream
        self.buffer = ""
        self.position = 0
        self.eof = False
        self.total = 0
        def invalid_constant(value):
            raise ValueError(f"Non-finite JSON value: {value}")
        self.decoder = json.JSONDecoder(object_pairs_hook=unique_object, parse_constant=invalid_constant)

    def read_more(self):
        if self.eof:
            return False
        self.buffer = self.buffer[self.position:]
        self.position = 0
        chunk = self.stream.read(min(max(len(self.buffer), 256 * 1024), 4 * 1024 * 1024))
        self.total += len(chunk)
        if self.total > MAX_DOCUMENT_CHARACTERS:
            raise ValueError("Decompressed source exceeds the document size limit")
        if not chunk:
            self.eof = True
        self.buffer += chunk
        return bool(chunk)

    def peek(self):
        while True:
            while self.position < len(self.buffer) and self.buffer[self.position] in " \r\n\t":
                self.position += 1
            if self.position < len(self.buffer):
                return self.buffer[self.position]
            if not self.read_more():
                return ""

    def expect(self, token):
        if self.peek() != token:
            raise ValueError(f"Expected JSON token {token!r}")
        self.position += 1

    def value(self):
        if not self.peek():
            raise ValueError("Unexpected end of JSON")
        while True:
            try:
                value, end = self.decoder.raw_decode(self.buffer, self.position)
                if end - self.position > MAX_VALUE_CHARACTERS:
                    raise ValueError("One GeoJSON feature exceeds the size limit")
                self.position = end
                return value
            except json.JSONDecodeError as error:
                if len(self.buffer) - self.position > MAX_VALUE_CHARACTERS:
                    raise ValueError("One GeoJSON feature exceeds the size limit") from error
                if not self.read_more():
                    raise ValueError("Invalid or truncated JSON") from error

    def features(self):
        self.expect("{")
        keys = set()
        document_type = None
        while self.peek() != "}":
            key = self.value()
            if not isinstance(key, str) or key in keys:
                raise ValueError("Invalid or duplicate FeatureCollection key")
            keys.add(key)
            self.expect(":")
            if key == "features":
                self.expect("[")
                if self.peek() != "]":
                    while True:
                        yield self.value()
                        if self.peek() == "]":
                            break
                        self.expect(",")
                self.expect("]")
            else:
                value = self.value()
                if key == "type":
                    document_type = value
                if key == "crs" and value is not None:
                    name = value.get("properties", {}).get("name") if isinstance(value, dict) else None
                    if name not in ("urn:ogc:def:crs:OGC:1.3:CRS84", "urn:ogc:def:crs:EPSG::4326", "EPSG:4326"):
                        raise ValueError("Source CRS is not WGS84 longitude/latitude")
            if self.peek() == "}":
                break
            self.expect(",")
            if self.peek() == "}":
                raise ValueError("Trailing comma in FeatureCollection")
        self.expect("}")
        if document_type != "FeatureCollection" or "features" not in keys or self.peek():
            raise ValueError("Expected one complete GeoJSON FeatureCollection")


def polygon_bounds(rings):
    if not isinstance(rings, list) or not rings:
        raise ValueError("A polygon must have an exterior ring")
    minimum_lon, maximum_lon, minimum_lat, maximum_lat = 180.0, -180.0, 90.0, -90.0
    points = 0
    for ring in rings:
        if not isinstance(ring, list) or len(ring) < 4 or ring[0] != ring[-1]:
            raise ValueError("Every polygon ring must be closed and contain at least four points")
        area = 0.0
        previous = None
        for point in ring:
            if not isinstance(point, list) or len(point) != 2 or any(
                isinstance(v, bool) or not isinstance(v, (int, float)) or not math.isfinite(v) for v in point
            ):
                raise ValueError("Expected finite [longitude, latitude] coordinates")
            lon, lat = point
            if not (-180 <= lon <= 180 and -90 <= lat <= 90):
                raise ValueError("Coordinates outside WGS84 bounds")
            if previous is not None:
                if abs(lon - previous[0]) > 180:
                    raise ValueError("An antimeridian crossing must be split into separate polygons")
                area += previous[0] * lat - lon * previous[1]
            previous = point
            minimum_lon = min(minimum_lon, lon)
            maximum_lon = max(maximum_lon, lon)
            minimum_lat = min(minimum_lat, lat)
            maximum_lat = max(maximum_lat, lat)
            points += 1
        if area == 0:
            raise ValueError("Degenerate polygon ring")
    return (minimum_lon, maximum_lon, minimum_lat, maximum_lat), points


def build(input_path, output_path, source_url=SOURCE_URL, version="2026", expected_sha256=None,
          minimum_communes=30_000, report_path=None):
    input_path, output_path = Path(input_path).resolve(), Path(output_path).resolve()
    if report_path is not None:
        report_path = Path(report_path).resolve()
        if report_path in (input_path, output_path):
            raise ValueError("Report cannot overwrite the source or database")
    if input_path == output_path or not 0 < input_path.stat().st_size <= MAX_COMPRESSED_BYTES:
        raise ValueError("Invalid source/output paths or compressed source size")
    checksum = digest(input_path)
    if expected_sha256 is not None and checksum != expected_sha256.lower():
        raise ValueError("Compressed source SHA256 does not match the expected digest")
    if not re.fullmatch(r"20\d{2}", version):
        raise ValueError("Expected a four-digit source vintage")
    output_path.parent.mkdir(parents=True, exist_ok=True)
    descriptor, temporary = tempfile.mkstemp(prefix=".municipalities-", suffix=".sqlite", dir=output_path.parent)
    os.close(descriptor)
    temporary = Path(temporary)
    connection = None
    counts = {"features": 0, "municipalities": 0, "polygons": 0, "rings": 0, "points": 0, "excluded_arrondissements": 0}
    try:
        connection = sqlite3.connect(temporary)
        connection.executescript("""
            PRAGMA foreign_keys=ON;
            PRAGMA cache_size=-8192;
            CREATE TABLE metadata(key TEXT PRIMARY KEY,value TEXT);
            CREATE TABLE municipalities(code TEXT PRIMARY KEY,name TEXT NOT NULL);
            CREATE TABLE polygons(id INTEGER PRIMARY KEY,commune_code TEXT NOT NULL REFERENCES municipalities(code),rings TEXT NOT NULL);
            CREATE INDEX polygons_commune ON polygons(commune_code);
            CREATE VIRTUAL TABLE polygon_bounds USING rtree(id,min_lon,max_lon,min_lat,max_lat);
        """)
        connection.execute("BEGIN")
        with gzip.open(input_path, "rt", encoding="utf-8", errors="strict") as stream:
            for feature in JSONStream(stream).features():
                counts["features"] += 1
                if not isinstance(feature, dict) or feature.get("type") != "Feature":
                    raise ValueError("Invalid GeoJSON feature")
                properties = feature.get("properties")
                if not isinstance(properties, dict):
                    raise ValueError("Missing municipality properties")
                parent = properties.get("commune")
                if parent not in (None, ""):
                    if not isinstance(parent, str) or not re.fullmatch(r"[0-9A-Z]{5}", parent):
                        raise ValueError("Invalid municipal arrondissement parent")
                    counts["excluded_arrondissements"] += 1
                    continue
                code, name = properties.get("code"), properties.get("nom")
                if not isinstance(code, str) or not re.fullmatch(r"[0-9A-Z]{5}", code):
                    raise ValueError("Invalid municipality INSEE code")
                if not isinstance(name, str) or not name.strip() or any(ord(c) < 32 for c in name):
                    raise ValueError(f"Invalid municipality name: {code}")
                geometry = feature.get("geometry")
                if not isinstance(geometry, dict) or geometry.get("type") not in ("Polygon", "MultiPolygon"):
                    raise ValueError(f"Unsupported municipality geometry: {code}")
                coords = geometry.get("coordinates")
                polygons = [coords] if geometry["type"] == "Polygon" else coords
                if not isinstance(polygons, list) or not polygons:
                    raise ValueError(f"Empty municipality geometry: {code}")
                connection.execute("INSERT INTO municipalities VALUES (?,?)", (code, name))
                counts["municipalities"] += 1
                for rings in polygons:
                    bounds, point_count = polygon_bounds(rings)
                    counts["polygons"] += 1
                    counts["rings"] += len(rings)
                    counts["points"] += point_count
                    connection.execute("INSERT INTO polygons VALUES (?,?,?)", (
                        counts["polygons"], code, json.dumps(rings, ensure_ascii=False, separators=(",", ":"), allow_nan=False)))
                    connection.execute("INSERT INTO polygon_bounds VALUES (?,?,?,?,?)", (counts["polygons"], *bounds))
        if counts["municipalities"] < minimum_communes or counts["polygons"] < counts["municipalities"]:
            raise ValueError("Source coverage is incomplete")
        metadata = {"schema_version": "1", "source_url": source_url, "license": LICENSE, "version": version,
                    "source_sha256_compressed": checksum,
                    "built_at": datetime.datetime.now(datetime.timezone.utc).isoformat(),
                    "source_bytes_compressed": str(input_path.stat().st_size),
                    **{key: str(value) for key, value in counts.items()}}
        connection.executemany("INSERT INTO metadata VALUES (?,?)", metadata.items())
        connection.commit()
        if connection.execute("PRAGMA integrity_check").fetchall() != [("ok",)]:
            raise ValueError("Compiled SQLite integrity check failed")
        if connection.execute("PRAGMA foreign_key_check").fetchall():
            raise ValueError("Compiled SQLite has dangling municipality references")
        if connection.execute("SELECT COUNT(*) FROM polygon_bounds").fetchone()[0] != counts["polygons"]:
            raise ValueError("Spatial index coverage differs from polygon coverage")
        connection.close()
        connection = None
        report = {**metadata, "counts": counts, "database_bytes": temporary.stat().st_size,
                  "database_sha256": digest(temporary)}
        os.chmod(temporary, 0o644)
        with temporary.open("rb") as handle:
            os.fsync(handle.fileno())
        os.replace(temporary, output_path)
        if report_path is not None:
            report_path.parent.mkdir(parents=True, exist_ok=True)
            descriptor, temp_report = tempfile.mkstemp(prefix=".municipalities-source-", suffix=".json", dir=report_path.parent)
            try:
                with os.fdopen(descriptor, "w", encoding="utf-8") as handle:
                    json.dump(report, handle, ensure_ascii=False, indent=2)
                    handle.write("\n")
                    handle.flush()
                    os.fsync(handle.fileno())
                os.chmod(temp_report, 0o644)
                os.replace(temp_report, report_path)
            finally:
                Path(temp_report).unlink(missing_ok=True)
        return report
    finally:
        if connection is not None:
            connection.close()
        temporary.unlink(missing_ok=True)
        Path(str(temporary) + "-journal").unlink(missing_ok=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--input", required=True, type=Path, help="Local official GeoJSON.gz")
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--report", type=Path)
    parser.add_argument("--source-url", default=SOURCE_URL)
    parser.add_argument("--version", default="2026")
    parser.add_argument("--expected-sha256")
    parser.add_argument("--minimum-communes", type=int, default=30_000)
    options = parser.parse_args()
    if options.minimum_communes < 1:
        parser.error("--minimum-communes must be positive")
    print(json.dumps(build(options.input, options.output, options.source_url, options.version,
                           options.expected_sha256, options.minimum_communes, options.report), ensure_ascii=False))


if __name__ == "__main__":
    main()
