#!/usr/bin/env python3
"""Extrait les fiches horaires PDF Ilévia (Lille / MEL).

Contrairement à Oise Mobilité (API Cityway `GetLines` + `Attachements`),
ilévia.fr ne publie pas d'API ouverte pour les fiches PDF. Les PDFs sont
servis depuis media.ilevia.fr, et le catalogue est embarqué dans les pages
Next.js (`listPdf` dans le payload RSC) :

  https://www.ilevia.fr/se-deplacer/horaires
  https://www.ilevia.fr/se-deplacer/horaires/ete-bus-lianes-tramway
  https://www.ilevia.fr/se-deplacer/horaires/horaires-d-ete-tramway

Le site et media.ilevia.fr sont derrière Cloudflare : un GET urllib classique
renvoie 403. Ce script utilise curl_cffi (impersonate Chrome) pour passer.

Dépendance :
  pip install curl_cffi
  # ou, dans un venv :
  python3 -m venv .venv && .venv/bin/pip install curl_cffi

Usage :
  python3 scripts/fetch_ilevia_timetables.py
  python3 scripts/fetch_ilevia_timetables.py --json
  python3 scripts/fetch_ilevia_timetables.py --line L1
  python3 scripts/fetch_ilevia_timetables.py --download /tmp/ilevia-pdfs
"""

from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path
from urllib.parse import urljoin

try:
    from curl_cffi import requests as cf_requests
except ImportError:  # pragma: no cover
    cf_requests = None  # type: ignore

TUM_NETWORK_ID = "ILE"
DISPLAY_NAME = "Ilévia (Métropole Européenne de Lille)"
SITE_ORIGIN = "https://www.ilevia.fr"
INDEX_PATH = "/se-deplacer/horaires"
MEDIA_BASE = "https://media.ilevia.fr/prod-cms/"

# Repli si le crawl de l'index échoue / hors saison.
FALLBACK_PAGES = [
    "/se-deplacer/horaires/ete-bus-lianes-tramway",
    "/se-deplacer/horaires/horaires-d-ete-tramway",
]

LINE_CODE_RE = re.compile(
    r"(?:^|/)(?:fiche-)?(?:\d+_)*(?:fiche-)?([A-Za-z0-9]+)(?:-web)?\.pdf$",
    re.I,
)
# Prefer explicit "fiche-CODE-web.pdf" when present.
FICHE_CODE_RE = re.compile(r"fiche-([A-Za-z0-9]+)-web\.pdf", re.I)
PAGE_LINK_RE = re.compile(r"/se-deplacer/horaires/[a-zA-Z0-9\-]+")


class FetchError(RuntimeError):
    pass


def _require_client() -> None:
    if cf_requests is None:
        raise FetchError(
            "Le module curl_cffi est requis (Cloudflare bloque urllib).\n"
            "Installez-le avec : pip install curl_cffi"
        )


def http_get(url: str, *, binary: bool = False) -> bytes | str:
    _require_client()
    assert cf_requests is not None
    resp = cf_requests.get(
        url,
        impersonate="chrome",
        timeout=45,
        headers={
            "Accept": "*/*" if binary else "text/html,application/json",
            "Referer": SITE_ORIGIN + "/",
            "User-Agent": "BusConnect/scripts",
        },
    )
    if resp.status_code >= 400:
        raise FetchError(f"HTTP {resp.status_code} pour {url}")
    return resp.content if binary else resp.text


def _unescape_rsc_object(raw: str, *, escaped: bool) -> str:
    """Extrait le premier objet JSON `{...}` depuis un fragment RSC."""
    out: list[str] = []
    i = 0
    depth = 0
    started = False
    while i < len(raw):
        ch = raw[i]
        if escaped and ch == "\\" and i + 1 < len(raw):
            nxt = raw[i + 1]
            if nxt == '"':
                out.append('"')
                i += 2
                continue
            if nxt == "\\":
                out.append("\\")
                i += 2
                continue
            if nxt == "n":
                out.append("\n")
                i += 2
                continue
            if nxt == "u" and i + 5 < len(raw):
                out.append(chr(int(raw[i + 2 : i + 6], 16)))
                i += 6
                continue
            out.append(nxt)
            i += 2
            continue
        if ch == "{":
            depth += 1
            started = True
        elif ch == "}":
            depth -= 1
        out.append(ch)
        i += 1
        if started and depth == 0:
            break
    return "".join(out)


def extract_list_pdf(html: str) -> dict | None:
    """Récupère l'objet `listPdf` embarqué dans le payload Next.js RSC."""
    marker_esc = 'listPdf\\":'
    marker_plain = 'listPdf":'
    if marker_esc in html:
        raw = html.split(marker_esc, 1)[1]
        escaped = True
    elif marker_plain in html:
        raw = html.split(marker_plain, 1)[1]
        escaped = False
    else:
        return None
    try:
        return json.loads(_unescape_rsc_object(raw, escaped=escaped))
    except json.JSONDecodeError as exc:
        raise FetchError(f"Décodage listPdf impossible : {exc}") from exc


def discover_page_paths(index_html: str) -> list[str]:
    found = sorted(set(PAGE_LINK_RE.findall(index_html)))
    return found or list(FALLBACK_PAGES)


def line_code_from_filename(filename: str | None) -> str | None:
    if not filename:
        return None
    m = FICHE_CODE_RE.search(filename)
    if m:
        return m.group(1)
    m = LINE_CODE_RE.search(filename.split("/")[-1])
    return m.group(1) if m else None


def media_url_for(filename: str) -> str:
    return urljoin(MEDIA_BASE, filename.lstrip("/"))


def documents_from_list_pdf(list_pdf: dict, *, page_path: str) -> list[dict]:
    items: list[dict] = []
    page_title = list_pdf.get("title") or page_path
    for category in list_pdf.get("categories") or []:
        cat_title = category.get("title") or ""
        for doc in category.get("documents") or []:
            file_info = doc.get("file") or {}
            filename = file_info.get("filename")
            if not filename or not str(filename).lower().endswith(".pdf"):
                continue
            items.append(
                {
                    "line_code": line_code_from_filename(filename),
                    "title": doc.get("title") or file_info.get("alt") or filename,
                    "slug": doc.get("slug"),
                    "category": cat_title,
                    "page_title": page_title,
                    "page_path": page_path,
                    "filename": filename,
                    "url": media_url_for(filename),
                    "cms_url": file_info.get("url"),
                }
            )
    return items


def fetch_catalog() -> list[dict]:
    index_url = SITE_ORIGIN + INDEX_PATH
    index_html = str(http_get(index_url))
    paths = discover_page_paths(index_html)

    items: list[dict] = []
    seen_urls: set[str] = set()
    for path in paths:
        html = str(http_get(SITE_ORIGIN + path))
        list_pdf = extract_list_pdf(html)
        if not list_pdf:
            continue
        for item in documents_from_list_pdf(list_pdf, page_path=path):
            url = item["url"]
            if url in seen_urls:
                continue
            seen_urls.add(url)
            items.append(item)

    # Tri stable : code de ligne puis titre.
    items.sort(
        key=lambda x: (
            (x.get("line_code") or "~").upper(),
            (x.get("title") or "").lower(),
        )
    )
    return items


def filter_line(items: list[dict], line: str) -> list[dict]:
    needle = line.strip().upper()
    if not needle:
        return items
    return [
        i
        for i in items
        if (i.get("line_code") or "").upper() == needle
        or needle in (i.get("title") or "").upper()
        or needle in (i.get("slug") or "").upper()
    ]


def download_pdfs(items: list[dict], dest: Path) -> list[dict]:
    dest.mkdir(parents=True, exist_ok=True)
    results = []
    for item in items:
        code = item.get("line_code") or "unknown"
        raw_name = Path(item["filename"]).name
        out_name = f"{code}_{raw_name}" if not raw_name.upper().startswith(code.upper()) else raw_name
        out_path = dest / out_name
        data = http_get(item["url"], binary=True)
        assert isinstance(data, (bytes, bytearray))
        if not data.startswith(b"%PDF"):
            raise FetchError(f"Contenu non-PDF pour {item['url']} ({out_path.name})")
        out_path.write_bytes(data)
        results.append({**item, "local_path": str(out_path), "bytes": len(data)})
        print(f"✓ {out_path.name} ({len(data)} octets)", file=sys.stderr)
    return results


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--json", action="store_true", help="Dump JSON normalisé")
    parser.add_argument(
        "--line",
        metavar="CODE",
        help="Filtre une ligne (ex: L1, 14, C8, RT)",
    )
    parser.add_argument(
        "--download",
        metavar="DIR",
        help="Télécharge les PDF dans ce dossier",
    )
    args = parser.parse_args()

    try:
        items = fetch_catalog()
    except FetchError as exc:
        print(f"Erreur: {exc}", file=sys.stderr)
        return 1

    if args.line:
        items = filter_line(items, args.line)

    downloaded = None
    if args.download:
        try:
            downloaded = download_pdfs(items, Path(args.download))
        except FetchError as exc:
            print(f"Erreur téléchargement: {exc}", file=sys.stderr)
            return 1
        items = downloaded

    if args.json:
        json.dump(
            {
                "network_id": TUM_NETWORK_ID,
                "source": "ilevia_cms_listPdf",
                "site": SITE_ORIGIN + INDEX_PATH,
                "media_base": MEDIA_BASE,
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
    print(f"Catalogue: {SITE_ORIGIN + INDEX_PATH}")
    print(f"PDF host: {MEDIA_BASE}")
    print(f"{len(items)} fiche(s) horaire(s) PDF\n")

    by_cat: dict[str, int] = {}
    for item in items:
        key = item.get("category") or item.get("page_title") or "?"
        by_cat[key] = by_cat.get(key, 0) + 1
    if by_cat:
        print("Par catégorie:")
        for cat, n in sorted(by_cat.items(), key=lambda x: (-x[1], x[0])):
            print(f"  - {cat}: {n}")
        print()

    for i, item in enumerate(items, 1):
        code = item.get("line_code") or "?"
        title = item.get("title") or item.get("filename")
        print(f"{i:03d}. [{code}] {title}")
        print(f"     {item['url']}")
        if item.get("local_path"):
            print(f"     → {item['local_path']}")

    print(
        "\nNote: pas d'équivalent Cityway ici — catalogue scrapé depuis listPdf "
        "(Next.js) + PDF sur media.ilevia.fr (Cloudflare → curl_cffi)."
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
