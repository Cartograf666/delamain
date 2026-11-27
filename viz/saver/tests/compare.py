#!/usr/bin/env python3
"""Pixel parity of Metal frames against WebGL references (METAL-PORT.md, sections 5.3 and 5.4).

For each PNG name present in both directories: PSNR, mean absolute error, p99 of the absolute error, the share of
pixels with max(|dR|,|dG|,|dB|) > 16 raw and with a +-1 px shift tolerance (the minimum over 9 shifts), a heatmap
|d| x 4, and a contact sheet (rows: views; columns: WebGL | Metal | heatmap). Thresholds are fixed by the spec and are
not options: static >= 38 dB and <= 0.5 %, painter and live >= 32 dB and <= 1 %.

Usage: compare.py <ref dir> <metal dir> <out dir> [--kind static|painter|live] [--sheet <png>]
Exit 0 when every pair passes, 1 when one fails, 2 on missing input.
"""
import argparse
import json
import os
import sys

import numpy as np
from PIL import Image, ImageDraw, ImageFont

THRESHOLDS = {"static": (38.0, 0.5), "painter": (32.0, 1.0), "live": (32.0, 1.0)}   # PSNR dB minimum, % pixels > 16 maximum
DELTA = 16


def load(path):
    return np.asarray(Image.open(path).convert("RGB"), dtype=np.int16)


def metrics(ref, metal):
    if ref.shape != metal.shape:
        raise ValueError(f"size {metal.shape[1]}x{metal.shape[0]} differs from the reference {ref.shape[1]}x{ref.shape[0]}")
    diff = np.abs(ref - metal)
    mse = float(np.mean(diff.astype(np.float64) ** 2))
    psnr = float("inf") if mse == 0 else 10 * np.log10(255.0 ** 2 / mse)
    peak = diff.max(axis=2)
    # +-1 px: the smallest per-pixel difference over the 9 shifts of the Metal frame (edge rows repeat)
    pad = np.pad(metal, ((1, 1), (1, 1), (0, 0)), mode="edge")
    h, w = ref.shape[:2]
    best = None
    for dy in (0, 1, 2):
        for dx in (0, 1, 2):
            d = np.abs(ref - pad[dy:dy + h, dx:dx + w]).max(axis=2)
            best = d if best is None else np.minimum(best, d)
    return {
        "psnr": round(psnr, 3),
        "mae": round(float(diff.mean()), 4),
        "p99": int(np.percentile(peak, 99)),
        "over16_raw_pct": round(float((peak > DELTA).mean() * 100), 4),
        "over16_tol_pct": round(float((best > DELTA).mean() * 100), 4),
        "max": int(peak.max()),
    }, peak


def heatmap(peak):
    v = np.clip(peak.astype(np.int32) * 4, 0, 255).astype(np.uint8)
    rgb = np.stack([v, np.clip(v.astype(np.int32) * 2 - 255, 0, 255).astype(np.uint8), np.zeros_like(v)], axis=2)
    rgb[peak > DELTA] = (255, 255, 255)   # over the threshold: white
    return Image.fromarray(rgb)


def font(size):
    for f in ("/System/Library/Fonts/Supplemental/Arial.ttf", "/System/Library/Fonts/Helvetica.ttc"):
        if os.path.exists(f):
            return ImageFont.truetype(f, size)
    return ImageFont.load_default()


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("ref"); ap.add_argument("metal"); ap.add_argument("out")
    ap.add_argument("--kind", default="static", choices=sorted(THRESHOLDS))
    ap.add_argument("--sheet")
    a = ap.parse_args()
    min_psnr, max_pct = THRESHOLDS[a.kind]
    names = sorted(n for n in os.listdir(a.ref) if n.endswith(".png") and os.path.exists(os.path.join(a.metal, n)))
    if not names:
        print("no PNG pairs", file=sys.stderr); return 2
    os.makedirs(a.out, exist_ok=True)
    rows, results, failed = [], [], 0
    for n in names:
        ref, metal = load(os.path.join(a.ref, n)), load(os.path.join(a.metal, n))
        m, peak = metrics(ref, metal)
        ok = m["psnr"] >= min_psnr and m["over16_tol_pct"] <= max_pct
        failed += not ok
        heat = heatmap(peak)
        heat.save(os.path.join(a.out, n.replace(".png", "-heat.png")))
        m.update(name=n, kind=a.kind, pass_=ok, thresholds={"psnr_min": min_psnr, "over16_tol_pct_max": max_pct})
        results.append(m)
        print(f"{'PASS' if ok else 'FAIL'} {n}: PSNR {m['psnr']:.2f} dB, MAE {m['mae']:.3f}, p99 {m['p99']}, "
              f">16 raw {m['over16_raw_pct']:.3f} %, >16 +-1px {m['over16_tol_pct']:.3f} %, max {m['max']}")
        rows.append((n, m, ok, Image.fromarray(ref.astype(np.uint8)), Image.fromarray(metal.astype(np.uint8)), heat))
    with open(os.path.join(a.out, "compare.json"), "w") as f:
        json.dump(results, f, indent=1)
    if a.sheet:
        w = 864; h = round(w * rows[0][3].height / rows[0][3].width); cap = 54
        sheet = Image.new("RGB", (w * 3, (h + cap) * len(rows) + 40), (12, 12, 18))
        d = ImageDraw.Draw(sheet)
        d.text((8, 8), f"WebGL (Chrome)  |  Metal (metal-frame)  |  |d| x 4, white = d > {DELTA}; {a.kind} thresholds: "
                       f"PSNR >= {min_psnr} dB, >16 (+-1 px) <= {max_pct} %", fill=(230, 230, 230), font=font(20))
        for i, (n, m, ok, r, mt, ht) in enumerate(rows):
            y = 40 + i * (h + cap)
            for j, im in enumerate((r, mt, ht)):
                sheet.paste(im.resize((w, h), Image.LANCZOS), (j * w, y + cap))
            d.text((8, y + 10), f"{n[:-4]}   PSNR {m['psnr']:.2f} dB   >16 raw {m['over16_raw_pct']:.3f} %   "
                                f">16 +-1px {m['over16_tol_pct']:.3f} %   MAE {m['mae']:.3f}   {'PASS' if ok else 'FAIL'}",
                   fill=(120, 230, 140) if ok else (255, 110, 110), font=font(22))
        sheet.save(a.sheet)
        print("sheet", a.sheet)
    print(f"{len(names) - failed}/{len(names)} pass ({a.kind})")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
