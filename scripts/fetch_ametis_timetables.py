#!/usr/bin/env python3
"""Extrait les fiches horaires PDF Amétis (Keolis Amiens / KEOL).

Source WordPress (redirige vers la page saison courante) :
  https://www.ametis.fr/telecharger-nos-fiches-horaires/

PDFs : storage.googleapis.com/is-wp-80-prod/…

Usage :
  python3 scripts/fetch_ametis_timetables.py
  python3 scripts/fetch_ametis_timetables.py --json
  python3 scripts/fetch_ametis_timetables.py --line N1
"""

from __future__ import annotations

import argparse
import json
import re
import sys
import urllib.parse
import urllib.request
from html.parser import HTMLParser

CATALOG_URL = "https://www.ametis.fr/telecharger-nos-fiches-horaires/"
TUM_NETWORK_ID = "KEOL"
DISPLAY_NAME = "Amétis (Keolis Amiens)"

SKIP_URL_RE = re.compile(r"accessibilite|rgaa|declaration", re.I)


class PDFLinkParser(HTMLParser):
    def __init__(self) -> None:
        super().__init__()
        self.links: list[tuple[str, str]] = []
        self._href: str | None = None
        self._parts: list[str] = []

    def handle_starttag(self, tag: str, attrs: list[tuple[str, str | None]]) -> None:
        if tag != "a":
            return
        href = dict(attrs).get("href")
        if href and ".pdf" in href.lower():
            self._href = href
            self._parts = []

    def handle_endtag(self, tag: str) -> None:
        if tag == "a" and self._href:
            title = re.sub(r"\s+", " ", "".join(self._parts)).strip()
            self.links.append((self._href, title))
            self._href = None
            self._parts = []

    def handle_data(self, data: str) -> None:
        if self._href is not None:
            self._parts.append(data)


def fetch(url: str) -> tuple[str, str]:
    req = urllib.request.Request(
        url,
        headers={
            "Accept": "text/html",
            "User-Agent": "BusConnect/scripts",
        },
    )
    with urllib.request.urlopen(req, timeout=30) as resp:
        return resp.geturl(), resp.read().decode("utf-8", "replace")


def extract_line_code(filename: str) -> str | None:
    name = urllib.parse.unquote(filename)
    patterns = [
        (r"(?i)Fiche_Nemo_(\d+)_Web\.pdf", lambda m: f"N{m.group(1)}"),
        (r"(?i)Fiche_Lianes_Web\.pdf", lambda m: "L"),
        (r"(?i)Fiche_CDV_Web\.pdf", lambda m: "CDV"),
        (r"(?i)Fiche_L_([A-Za-z0-9]+)_Web\.pdf", lambda m: m.group(1).upper()),
        (r"(?i)FH-NAV-([A-Za-z0-9]+)\.pdf", lambda m: m.group(1).upper()),
        (r"(?i)^R(\d+)\.pdf$", lambda m: f"R{m.group(1)}"),
        (r"(?i)^T(\d+)\.pdf$", lambda m: f"T{m.group(1)}"),
    ]
    for pattern, builder in patterns:
        m = re.search(pattern, name)
        if m:
            return builder(m)
    return None


def parse_documents(html: str) -> list[dict]:
    parser = PDFLinkParser()
    parser.feed(html)
    items: list[dict] = []
    seen: set[str] = set()
    for href, title in parser.links:
        if SKIP_URL_RE.search(href):
            continue
        if href.startswith("//"):
            href = "https:" + href
        elif href.startswith("/"):
            href = "https://www.ametis.fr" + href
        if href in seen:
            continue
        seen.add(href)
        filename = urllib.parse.unquote(href.rsplit("/", 1)[-1])
        code = extract_line_code(filename)
        if not code:
            continue
        items.append(
            {
                "line_code": code,
                "title": title or f"Ligne {code}",
                "filename": filename,
                "url": href,
            }
        )
    return items


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--json", action="store_true")
    parser.add_argument("--line", metavar="CODE", help="Filtre (ex: N1, 8, R61)")
    args = parser.parse_args()

    final_url, html = fetch(CATALOG_URL)
    items = parse_documents(html)
    if args.line:
        needle = args.line.strip().upper()
        items = [
            i
            for i in items
            if i["line_code"].upper() == needle or needle in i["title"].upper()
        ]

    if args.json:
        json.dump(
            {
                "network_id": TUM_NETWORK_ID,
                "source": "ametis_wordpress",
                "catalog_url": CATALOG_URL,
                "resolved_url": final_url,
                "count": len(items),
                "timetables": items,
            },
            sys.stdout,
            ensure_ascii=False,
            indent=2,
        )
        print()
        return 0

    print(DISPLAY_NAME)
    print(f"TUM network_id: {TUM_NETWORK_ID}")
    print(f"Catalogue: {CATALOG_URL}")
    print(f"Résolu: {final_url}")
    print(f"{len(items)} fiche(s) horaire(s) PDF\n")
    for i, item in enumerate(items, 1):
        print(f"{i:03d}. [{item['line_code']}] {item['title']}")
        print(f"     {item['url']}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
