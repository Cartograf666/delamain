#!/usr/bin/env python3
"""Hub-centred crop check for the S6 frozen frames: METAL-PORT.md 5.3 compares whole frames, where a hub is a small part, so a
wrong hub height still passes it (1.5x instead of 2.4x scores 35 dB whole-frame). Every frame is centred on its hub; this compares
the central 700 x 1000 px of each ref/metal pair.
Usage: s6-crop.py <ref dir> <metal dir> [min PSNR dB, default 45]   exit 0 all pairs at or above, 1 otherwise."""
import sys, glob, os
import numpy as np
from PIL import Image

W, H = 700, 1000

def crop(path):
    im = np.asarray(Image.open(path).convert("RGB")).astype(float)
    h, w = im.shape[:2]
    return im[h // 2 - H // 2:h // 2 + H // 2, w // 2 - W // 2:w // 2 + W // 2]

def main():
    ref, metal = sys.argv[1], sys.argv[2]
    floor = float(sys.argv[3]) if len(sys.argv) > 3 else 45.0
    names = sorted(os.path.basename(p) for p in glob.glob(os.path.join(ref, "*.png")))
    if not names: print("FAIL no frames in", ref); return 1
    bad = 0
    for n in names:
        a, b = crop(os.path.join(ref, n)), crop(os.path.join(metal, n))
        mse = ((a - b) ** 2).mean()
        psnr = 99.0 if mse == 0 else 10 * np.log10(255 ** 2 / mse)
        ok = psnr >= floor
        bad += not ok
        print(f"{'PASS' if ok else 'FAIL'} {n}: hub crop PSNR {psnr:.2f} dB (floor {floor:g}), MAE {np.abs(a - b).mean():.3f}")
    return 1 if bad else 0

sys.exit(main())
