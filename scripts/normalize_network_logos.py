#!/usr/bin/env python3
"""
Recadre + exporte en HD/4K tous les logos (PNG + SVG raster embarqué).

Usage :
  scripts/.venv-logos/bin/python scripts/normalize_network_logos.py --apply --force --hd4k

  # Réseaux + régions
  scripts/.venv-logos/bin/python scripts/normalize_network_logos.py --apply --force --hd4k --all-dirs
"""

from __future__ import annotations

import argparse
import base64
import io
import re
import shutil
import sys
from dataclasses import dataclass
from pathlib import Path

try:
    from PIL import Image
except ImportError:
    print(
        "Pillow manquant. Crée le venv :\n"
        "  python3 -m venv scripts/.venv-logos\n"
        "  scripts/.venv-logos/bin/pip install Pillow\n",
        file=sys.stderr,
    )
    sys.exit(1)

EMBEDDED_RE = re.compile(
    r"data:image/(png|jpe?g|webp);base64,([A-Za-z0-9+/=\s]+)",
    re.IGNORECASE,
)

ROOT = Path(__file__).resolve().parents[1]
DEFAULT_DIR = ROOT / "TUM" / "Logos" / "networks"
REGIONS_DIR = ROOT / "TUM" / "Logos" / "regions"
HD4K_SIDE = 3840


@dataclass
class Analysis:
    path: Path
    canvas: tuple[int, int]
    content: tuple[int, int] | None
    fill: float
    source: str


def has_useful_alpha(im: Image.Image, sample_step: int = 4) -> bool:
    rgba = im.convert("RGBA")
    w, h = rgba.size
    pix = rgba.load()
    transparent = 0
    opaque = 0
    for y in range(0, h, sample_step):
        for x in range(0, w, sample_step):
            a = pix[x, y][3]
            if a < 16:
                transparent += 1
            elif a > 240:
                opaque += 1
    total = transparent + opaque
    if total == 0:
        return False
    return transparent / total > 0.02 and opaque > 0


def content_bbox(
    im: Image.Image,
    alpha_thr: int = 12,
    white_thr: int = 250,
) -> tuple[int, int, int, int] | None:
    rgba = im.convert("RGBA")
    w, h = rgba.size
    pix = rgba.load()
    use_alpha = has_useful_alpha(rgba)

    x0, y0, x1, y1 = w, h, -1, -1
    for y in range(h):
        for x in range(w):
            r, g, b, a = pix[x, y]
            if use_alpha:
                if a < alpha_thr:
                    continue
            else:
                if r >= white_thr and g >= white_thr and b >= white_thr:
                    continue
                if a < alpha_thr:
                    continue
            x0 = min(x0, x)
            y0 = min(y0, y)
            x1 = max(x1, x)
            y1 = max(y1, y)

    if x1 < 0:
        return None
    return x0, y0, x1, y1


def normalize_image(
    im: Image.Image,
    padding: float,
    target_side: int,
) -> tuple[Image.Image, float, tuple[int, int]]:
    """
    Recadre sur le contenu + padding, puis met le plus grand côté à target_side (HD/4K).
    Retourne (image, fill_avant, taille_après_crop_avant_scale).
    """
    rgba = im.convert("RGBA")
    w, h = rgba.size
    bb = content_bbox(rgba)
    if bb is None:
        # Pas de bbox : on upscale quand même le canvas entier
        longest = max(w, h)
        if longest != target_side and longest > 0:
            scale = target_side / float(longest)
            rgba = rgba.resize(
                (max(1, int(w * scale)), max(1, int(h * scale))),
                Image.Resampling.LANCZOS,
            )
        return rgba, 0.0, (w, h)

    x0, y0, x1, y1 = bb
    cw, ch = x1 - x0 + 1, y1 - y0 + 1
    fill = (cw * ch) / float(w * h)

    pad = int(round(max(cw, ch) * padding))
    left = max(0, x0 - pad)
    top = max(0, y0 - pad)
    right = min(w, x1 + 1 + pad)
    bottom = min(h, y1 + 1 + pad)
    cropped = rgba.crop((left, top, right, bottom))
    crop_size = cropped.size

    cw2, ch2 = cropped.size
    longest = max(cw2, ch2)
    if longest > 0 and longest != target_side:
        scale = target_side / float(longest)
        cropped = cropped.resize(
            (max(1, int(round(cw2 * scale))), max(1, int(round(ch2 * scale)))),
            Image.Resampling.LANCZOS,
        )

    return cropped, fill, crop_size


def image_to_png_bytes(im: Image.Image) -> bytes:
    buf = io.BytesIO()
    # PNG HD sans perte, compression raisonnable
    im.save(buf, format="PNG", optimize=True, compress_level=6)
    return buf.getvalue()


def extract_embedded_raster(svg_text: str) -> tuple[bytes, str] | None:
    m = EMBEDDED_RE.search(svg_text)
    if not m:
        return None
    kind = m.group(1).lower()
    b64 = re.sub(r"\s+", "", m.group(2))
    try:
        data = base64.b64decode(b64)
    except Exception:
        return None
    return data, kind


def wrap_png_as_svg(png_bytes: bytes, width: int, height: int) -> str:
    b64 = base64.b64encode(png_bytes).decode("ascii")
    return (
        '<?xml version="1.0" encoding="UTF-8"?>\n'
        '<svg xmlns="http://www.w3.org/2000/svg" '
        'xmlns:xlink="http://www.w3.org/1999/xlink" '
        f'viewBox="0 0 {width} {height}" '
        'preserveAspectRatio="xMidYMid meet">\n'
        f'  <image x="0" y="0" width="{width}" height="{height}" '
        f'xlink:href="data:image/png;base64,{b64}"/>\n'
        "</svg>\n"
    )


def load_candidate(path: Path) -> tuple[Image.Image, str] | None:
    suffix = path.suffix.lower()
    if suffix in {".png", ".jpg", ".jpeg", ".webp"}:
        return Image.open(path), "png" if suffix == ".png" else "raster"
    if suffix == ".svg":
        text = path.read_text(encoding="utf-8", errors="ignore")
        emb = extract_embedded_raster(text)
        if not emb:
            return None
        data, _kind = emb
        return Image.open(io.BytesIO(data)), "svg-embedded"
    return None


def should_skip_name(name: str, include_dark: bool) -> bool:
    if name.startswith(".") or name.startswith("_"):
        return True
    stem = Path(name).stem.lower()
    if not include_dark and "_dark" in stem:
        return True
    return False


def analyze_file(path: Path) -> Analysis:
    loaded = load_candidate(path)
    if loaded is None:
        if path.suffix.lower() == ".svg":
            return Analysis(path, (0, 0), None, 0.0, "svg-pure")
        return Analysis(path, (0, 0), None, 0.0, "skip")

    im, source = loaded
    w, h = im.size
    bb = content_bbox(im)
    if bb is None:
        return Analysis(path, (w, h), None, 0.0, source)
    x0, y0, x1, y1 = bb
    cw, ch = x1 - x0 + 1, y1 - y0 + 1
    fill = (cw * ch) / float(w * h)
    return Analysis(path, (w, h), (cw, ch), fill, source)


def sync_twin(
    path: Path,
    png_bytes: bytes,
    width: int,
    height: int,
    backup_dir: Path | None,
    *,
    max_svg_embed_bytes: int = 700_000,
) -> str:
    """
    Synchronise le jumeau. En HD/4K on privilégie le PNG (prioritaire iOS) :
    on n'embarque pas de base64 énorme dans les SVG.
    """
    extra = ""
    if path.suffix.lower() == ".svg":
        twin = path.with_suffix(".png")
        if backup_dir is not None and twin.exists() and not (backup_dir / twin.name).exists():
            shutil.copy2(twin, backup_dir / twin.name)
        twin.write_bytes(png_bytes)
        extra = f" + png {twin.name}"
        # SVG allégé seulement si raisonnable
        if len(png_bytes) <= max_svg_embed_bytes:
            path.write_text(wrap_png_as_svg(png_bytes, width, height), encoding="utf-8")
        else:
            extra += " (svg non réécrit, trop lourd)"
    elif path.suffix.lower() == ".png":
        twin = path.with_suffix(".svg")
        if twin.exists():
            text = twin.read_text(encoding="utf-8", errors="ignore")
            if extract_embedded_raster(text) and len(png_bytes) <= max_svg_embed_bytes:
                if backup_dir is not None and not (backup_dir / twin.name).exists():
                    shutil.copy2(twin, backup_dir / twin.name)
                twin.write_text(wrap_png_as_svg(png_bytes, width, height), encoding="utf-8")
                extra = f" + sync {twin.name}"
    return extra


def process_file(
    path: Path,
    *,
    apply: bool,
    padding: float,
    min_fill: float,
    target_side: int,
    force: bool,
    backup_dir: Path | None,
) -> str:
    analysis = analyze_file(path)
    if analysis.source == "svg-pure":
        return f"SKIP  pure-svg (vectoriel)           {path.name}"
    if analysis.source == "skip":
        return f"SKIP  unsupported                   {path.name}"

    needs_crop = analysis.fill < min_fill or analysis.content is None
    # Toujours redimensionner en HD si force, ou si le côté max < target
    longest = max(analysis.canvas) if analysis.canvas != (0, 0) else 0
    needs_hd = force or longest < target_side * 0.9

    if not force and not needs_crop and not needs_hd:
        return (
            f"OK    fill={analysis.fill:.0%} size={analysis.canvas[0]}×{analysis.canvas[1]}  "
            f"{path.name}"
        )

    loaded = load_candidate(path)
    assert loaded is not None
    im, source = loaded
    normalized, fill_before, crop_size = normalize_image(
        im, padding=padding, target_side=target_side
    )
    nw, nh = normalized.size
    png_bytes = image_to_png_bytes(normalized)

    action = "DRY" if not apply else "WRITE"
    msg = (
        f"{action:5s} fill {fill_before:.0%}  crop {crop_size[0]}×{crop_size[1]} "
        f"→ HD {nw}×{nh}   {path.name}"
    )

    if not apply:
        return msg

    if backup_dir is not None:
        backup_dir.mkdir(parents=True, exist_ok=True)
        if not (backup_dir / path.name).exists():
            shutil.copy2(path, backup_dir / path.name)

    # Sortie canonique HD = PNG (prioritaire dans LocalLogoResolver iOS)
    out_png = path if path.suffix.lower() == ".png" else path.with_suffix(".png")
    if out_png != path and out_png.exists() and backup_dir is not None:
        if not (backup_dir / out_png.name).exists():
            shutil.copy2(out_png, backup_dir / out_png.name)
    out_png.write_bytes(png_bytes)
    if out_png != path:
        msg += f" → {out_png.name}"

    # SVG jumeau / source : réécrit seulement si le PNG reste raisonnable
    svg_path = path if path.suffix.lower() == ".svg" else path.with_suffix(".svg")
    if svg_path.exists() or path.suffix.lower() == ".svg":
        svg_target = svg_path if svg_path.exists() else path
        existing = (
            svg_target.read_text(encoding="utf-8", errors="ignore")
            if svg_target.exists()
            else ""
        )
        is_embedded = bool(extract_embedded_raster(existing)) if existing else path.suffix.lower() == ".svg"
        if is_embedded and len(png_bytes) <= 700_000:
            if backup_dir is not None and svg_target.exists() and not (backup_dir / svg_target.name).exists():
                shutil.copy2(svg_target, backup_dir / svg_target.name)
            svg_target.write_text(wrap_png_as_svg(png_bytes, nw, nh), encoding="utf-8")
            msg += f" + svg {svg_target.name}"
        elif is_embedded:
            msg += " (svg non réécrit, PNG HD prioritaire)"

    return msg


def restore_from_backup(root: Path) -> int:
    backup = root / "_backup_normalize"
    if not backup.is_dir():
        return 0
    n = 0
    for src in backup.iterdir():
        if not src.is_file():
            continue
        dst = root / src.name
        shutil.copy2(src, dst)
        n += 1
    return n


def collect_files(root: Path, include_dark: bool) -> list[Path]:
    return sorted(
        [
            p
            for p in root.iterdir()
            if p.is_file()
            and p.suffix.lower() in {".png", ".svg", ".jpg", ".jpeg", ".webp"}
            and not should_skip_name(p.name, include_dark)
        ]
    )


def process_directory(
    root: Path,
    *,
    apply: bool,
    padding: float,
    min_fill: float,
    target_side: int,
    force: bool,
    include_dark: bool,
    no_backup: bool,
    restore: bool,
) -> int:
    if not root.is_dir():
        print(f"Dossier introuvable: {root}", file=sys.stderr)
        return 1

    if restore and apply:
        n = restore_from_backup(root)
        if n:
            print(f"↩  Restauré {n} fichier(s) depuis _backup_normalize\n")

    files = collect_files(root, include_dark)
    if not files:
        print(f"Aucun logo dans {root}")
        return 0

    backup_dir = None if (no_backup or not apply) else root / "_backup_normalize"

    print(
        f"{'APPLY' if apply else 'DRY-RUN'} — {len(files)} fichiers\n"
        f"dir={root}\n"
        f"padding={padding:.0%}  min-fill={min_fill:.0%}  "
        f"target={target_side}px (HD)  force={force}\n"
    )

    wrote = 0
    skipped = 0
    for path in files:
        if path.suffix.lower() == ".svg" and path.with_suffix(".png").exists():
            print(f"SKIP  twin-png-exists (sync via png)  {path.name}")
            skipped += 1
            continue

        line = process_file(
            path,
            apply=apply,
            padding=padding,
            min_fill=min_fill,
            target_side=target_side,
            force=force,
            backup_dir=backup_dir,
        )
        print(line)
        if line.startswith(("WRITE", "DRY")):
            wrote += 1
        else:
            skipped += 1

    print()
    if apply:
        print(f"→ {root.name}: {wrote} écrit(s), {skipped} ignoré(s)")
        if backup_dir is not None and backup_dir.exists():
            print(f"  Backup: {backup_dir}")
    else:
        print(f"→ {root.name}: {wrote} à traiter, {skipped} ok/ignorés")
    print()
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Recadre les logos réseau en HD/4K pour un affichage homogène."
    )
    parser.add_argument("--dir", type=Path, default=DEFAULT_DIR)
    parser.add_argument(
        "--all-dirs",
        action="store_true",
        help="Traite networks/ et regions/",
    )
    parser.add_argument("--apply", action="store_true")
    parser.add_argument("--padding", type=float, default=0.10)
    parser.add_argument(
        "--min-fill",
        type=float,
        default=0.70,
        help="Recadre si fill < valeur (ignoré avec --force)",
    )
    parser.add_argument(
        "--target-side",
        type=int,
        default=2048,
        help="Plus grand côté de sortie en pixels (défaut 2048)",
    )
    parser.add_argument(
        "--hd4k",
        action="store_true",
        help=f"Alias : --target-side {HD4K_SIDE} --force",
    )
    parser.add_argument(
        "--force",
        action="store_true",
        help="Retraite tous les logos (crop + HD), même déjà bien remplis",
    )
    parser.add_argument("--include-dark", action="store_true")
    parser.add_argument("--no-backup", action="store_true")
    parser.add_argument(
        "--restore",
        action="store_true",
        help="Restaure d'abord depuis _backup_normalize avant de traiter",
    )
    args = parser.parse_args()

    force = args.force or args.hd4k
    target_side = HD4K_SIDE if args.hd4k else args.target_side
    min_fill = 1.01 if force else args.min_fill

    dirs = [DEFAULT_DIR, REGIONS_DIR] if args.all_dirs else [args.dir]

    code = 0
    for d in dirs:
        code |= process_directory(
            d,
            apply=args.apply,
            padding=args.padding,
            min_fill=min_fill,
            target_side=target_side,
            force=force,
            include_dark=args.include_dark,
            no_backup=args.no_backup,
            restore=args.restore,
        )
    if not args.apply:
        print("Relance avec --apply --force --hd4k --all-dirs pour écrire en 4K.")
    return code


if __name__ == "__main__":
    raise SystemExit(main())
