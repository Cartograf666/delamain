#!/usr/bin/env python3
"""S7 frozen frame: the working district's own light, WebGL vs Metal (METAL-PORT.md, section 4.2 S7).

Reads work-L0..L3.png from both directories (s7-capture-ref.cjs, s7-frame.swift). The district's windows and halos cover
about 0.02 % of a 3456x2234 frame, so the whole-frame and even a cropped section 5.3 comparison cannot tell level 3 from
level 0. This adds two things:
  1. crops of every level to the box of pixels the reference changes between level 0 and levels 1-3 (+16 px), written to
     <out>/ref and <out>/metal for compare.py --kind live;
  2. the work layer itself, Lk - L0 on each side: the mask of pixels changed by more than 4 (recall and precision with a
     +-1 px tolerance, each >= 0.95) and the summed |delta| (Metal / WebGL within 0.9 ... 1.1).
Usage: s7-work-check.py <ref dir> <metal dir> <out dir>; exit 1 when a level fails.
"""
import os
import sys

import numpy as np
from PIL import Image

MASK, RECALL, ENERGY = 4, 0.95, (0.9, 1.1)


def load(d, level):
    return np.asarray(Image.open(os.path.join(d, f"work-L{level}.png")).convert("RGB")).astype(np.int32)


def grow(m):
    out = m.copy()
    for dy in (-1, 0, 1):
        for dx in (-1, 0, 1):
            out |= np.roll(np.roll(m, dy, 0), dx, 1)
    return out


def main():
    ref, metal, out = sys.argv[1:4]
    r0, m0 = load(ref, 0), load(metal, 0)
    changed = np.zeros(r0.shape[:2], bool)
    for level in (1, 2, 3):
        changed |= np.abs(load(ref, level) - r0).max(axis=2) > MASK
    if not changed.any():
        print("FAIL work layer: the reference does not change between levels (the district is off screen?)")
        return 1
    ys, xs = np.nonzero(changed)
    box = (max(0, xs.min() - 16), max(0, ys.min() - 16), min(r0.shape[1], xs.max() + 17), min(r0.shape[0], ys.max() + 17))
    for side, d in (("ref", ref), ("metal", metal)):
        os.makedirs(os.path.join(out, side), exist_ok=True)
        for level in range(4):
            Image.open(os.path.join(d, f"work-L{level}.png")).crop(box).save(os.path.join(out, side, f"work-L{level}.png"))
    print(f"district box {box}")
    fails = 0
    for level in (1, 2, 3):
        dr, dm = load(ref, level) - r0, load(metal, level) - m0
        mr, mm = np.abs(dr).max(axis=2) > MASK, np.abs(dm).max(axis=2) > MASK
        recall = (mr & grow(mm)).sum() / max(1, mr.sum())
        precision = (mm & grow(mr)).sum() / max(1, mm.sum())
        er, em = int(np.abs(dr).sum()), int(np.abs(dm).sum())
        ratio = em / er if er else (1.0 if em == 0 else float("inf"))
        ok = recall >= RECALL and precision >= RECALL and ENERGY[0] <= ratio <= ENERGY[1]
        fails += not ok
        print(f"{'PASS' if ok else 'FAIL'} work layer L{level}: changed px WebGL {int(mr.sum())} Metal {int(mm.sum())}, "
              f"recall {recall:.3f} precision {precision:.3f} (>= {RECALL}), energy Metal/WebGL {ratio:.3f} "
              f"({ENERGY[0]} ... {ENERGY[1]})")
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())
