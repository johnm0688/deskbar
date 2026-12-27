#!/usr/bin/env python3
"""Rebuild assets/fonts/embedded from the full fonts. Needs: pip install fonttools

Usage: subset_fonts.py path/to/FontAwesome5-Solid+Brands+Regular.woff
Subsets are renamed because the font licences reserve the original names.
"""
import sys
from pathlib import Path

from fontTools import subset
from fontTools.ttLib import TTFont

ROOT = Path(__file__).resolve().parents[1] / "assets/fonts"
TEXT = [*range(0x20, 0x7F), *range(0xA0, 0x180), *range(0x2010, 0x2028), 0x2030, 0x2032, 0x2033, 0x2039, 0x203A,
        0x20AC, 0x2190, 0x2191, 0x2192, 0x2193, 0x2212, 0x2713]
MONO = [*range(0x20, 0x7F), 0x2026]
ICONS = [0xF00B, 0xF00C, 0xF00D, 0xF011, 0xF013, 0xF015, 0xF017, 0xF019, 0xF021, 0xF025, 0xF030, 0xF03D, 0xF048, 0xF04B,
         0xF04C, 0xF051, 0xF053, 0xF054, 0xF067, 0xF068, 0xF06E, 0xF071, 0xF073, 0xF075, 0xF085, 0xF093, 0xF095, 0xF0AE,
         0xF0C2, 0xF0E7, 0xF0EB, 0xF0F3, 0xF108, 0xF120, 0xF126, 0xF130, 0xF185, 0xF186, 0xF1EB, 0xF1F6, 0xF253, 0xF2C9,
         0xF2F2, 0xF3C5, 0xF001, 0xF023, 0xF059, 0xF0AD, 0xF287, 0xF3ED]


def build(source, target, name, wanted):
    font = TTFont(source)
    available = font.getBestCmap()
    options = subset.Options(hinting=False, layout_features=["kern"], name_IDs=[0, 13, 14], notdef_outline=True)
    s = subset.Subsetter(options)
    s.populate(unicodes=[c for c in wanted if c in available])
    s.subset(font)
    for name_id, value in ((1, name), (2, "Regular"), (4, name), (6, name.replace(" ", ""))):
        font["name"].setName(value, name_id, 3, 1, 0x409)
    font.flavor = None
    font.save(target)
    print(f"{target.name}: {target.stat().st_size // 1024} KB, missing {[hex(c) for c in wanted if c not in available]}")


out = ROOT / "embedded"
out.mkdir(exist_ok=True)
build(ROOT / "Inter-Regular.ttf", out / "text.ttf", "Deskbar Text", TEXT)
build(ROOT / "Inter-SemiBold.ttf", out / "label.ttf", "Deskbar Label", TEXT)
build(ROOT / "Inter-Bold.ttf", out / "title.ttf", "Deskbar Title", TEXT)
build(ROOT / "JetBrainsMono-Regular.ttf", out / "mono.ttf", "Deskbar Mono", MONO)
if len(sys.argv) > 1:
    build(sys.argv[1], out / "icons.ttf", "Deskbar Icons", ICONS)
