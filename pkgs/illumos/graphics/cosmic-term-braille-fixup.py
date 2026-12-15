#!/usr/bin/env python3
"""cosmic-term source fixup: draw Braille Patterns (U+2800-28FF) ourselves.

cosmic-term renders its terminal grid through cryoglyph (cosmic's glyphon fork),
which rasterizes each glyph from the font via cosmic-text's SwashCache.  btm and
htop plot their graphs in Braille Patterns, and no terminal font the maintainer
likes carries that block; cosmic-text then falls back to a proportional font and
the dots render wide and blocky.  wezterm avoids this by drawing braille itself
(its custom_block_glyphs), bypassing the font.

This fixup does the same in cryoglyph: in the prepare() glyph loop, when the
original codepoint (recovered from run.text[glyph.start..glyph.end]) is braille,
it synthesizes an 8-bit Mask image with the 2x4 dot grid filled to the cell and
uses it instead of the font glyph.  Everything downstream (atlas packing, GPU
upload, quad emission) consumes the Mask image unchanged.  The result is
font-agnostic crisp braille, so the terminal keeps whatever font the user set.

NB: run this as the cosmic-term cargoApp `prep` hook, with $PWD at the unpacked
cosmic-term source.  The vendored cryoglyph lives under the cargo vendor dir.
"""
import sys
from pathlib import Path
import hashlib
import json

# The braille_mask helper, appended to cryoglyph's text_render.rs.  It builds a
# Mask SwashImage sized to the cell and fills the set dots as solid rectangles.
# Unicode braille bit -> (column, row) in a 2-wide x 4-tall grid:
#   0x01 dot1 (0,0)  0x08 dot4 (1,0)
#   0x02 dot2 (0,1)  0x10 dot5 (1,1)
#   0x04 dot3 (0,2)  0x20 dot6 (1,2)
#   0x40 dot7 (0,3)  0x80 dot8 (1,3)
HELPER = r'''
/// Rasterize a Braille Patterns code point (U+2800..=U+28FF) into a cell-sized
/// 8-bit alpha Mask image, so the terminal draws braille itself rather than
/// relying on a font glyph (which a terminal font often lacks or renders wide).
///
/// `cell_w`/`cell_h` are the physical pixel size of a terminal cell; `top` is
/// the cell's ascent (placement.top), matching how the font path positions a
/// glyph above the baseline.  Returns None for a non-braille code point.
fn braille_mask(ch: char, cell_w: i32, cell_h: i32, top: i32) -> Option<cosmic_text::SwashImage> {
    let cp = ch as u32;
    if !(0x2800..=0x28FF).contains(&cp) {
        return None;
    }
    let w = cell_w.max(1);
    let h = cell_h.max(1);
    let bits = (cp - 0x2800) as u8;

    // Two dot columns, four dot rows.  Each dot occupies a sub-cell; the filled
    // disc is a centered square sized to a fraction of the sub-cell so adjacent
    // set dots stay visually separate (as in a physical braille cell).
    let col_w = w as f32 / 2.0;
    let row_h = h as f32 / 4.0;
    let dot = (col_w.min(row_h) * 0.62).max(1.0);
    let mut data = vec![0u8; (w * h) as usize];

    // Bit -> (col, row).  Index 0..=7 are dots 1,2,3,7 (col 0) and 4,5,6,8 (col 1).
    const DOTS: [(u8, i32, i32); 8] = [
        (0x01, 0, 0), (0x02, 0, 1), (0x04, 0, 2), (0x40, 0, 3),
        (0x08, 1, 0), (0x10, 1, 1), (0x20, 1, 2), (0x80, 1, 3),
    ];
    for &(mask, c, r) in DOTS.iter() {
        if bits & mask == 0 {
            continue;
        }
        let cx = (c as f32 + 0.5) * col_w;
        let cy = (r as f32 + 0.5) * row_h;
        let x0 = (cx - dot / 2.0).round().max(0.0) as i32;
        let y0 = (cy - dot / 2.0).round().max(0.0) as i32;
        let x1 = (x0 + dot.round() as i32).min(w);
        let y1 = (y0 + dot.round() as i32).min(h);
        for y in y0..y1 {
            for x in x0..x1 {
                data[(y * w + x) as usize] = 0xFF;
            }
        }
    }

    Some(cosmic_text::SwashImage {
        source: Default::default(),
        content: cosmic_text::SwashContent::Mask,
        placement: cosmic_text::Placement {
            left: 0,
            top,
            width: w as u32,
            height: h as u32,
        },
        data,
    })
}
'''

# The original uncached-image line, and its braille-aware replacement.  We keep
# the font image when the code point is not braille, else swap in our mask.
OLD = """                        let Some(image) =
                            cache.get_image_uncached(font_system, physical_glyph.cache_key)
                        else {
                            continue;
                        };"""

NEW = """                        let braille = run.text
                            .get(glyph.start..glyph.end)
                            .and_then(|s| s.chars().next())
                            .and_then(|ch| {
                                let cell_w = glyph.w.round() as i32;
                                let cell_h = (run.line_height * text_area.scale).round() as i32;
                                let top = (glyph.font_size * 0.8).round() as i32;
                                braille_mask(ch, cell_w, cell_h, top)
                            });
                        let image_owned;
                        let image = match braille {
                            Some(ref img) => img,
                            None => {
                                image_owned = cache
                                    .get_image_uncached(font_system, physical_glyph.cache_key);
                                let Some(ref img) = image_owned else {
                                    continue;
                                };
                                img
                            }
                        };"""


def restamp_checksum(path: Path) -> None:
    """Update path's sha256 in its vendored crate's .cargo-checksum.json.

    The crate root is the directory holding .cargo-checksum.json at or above
    path; the file key is path relative to that root.
    """
    crate = path.parent
    while crate != crate.parent and not (crate / ".cargo-checksum.json").exists():
        crate = crate.parent
    ck = crate / ".cargo-checksum.json"
    if not ck.exists():
        print(f"FATAL: braille fixup: no .cargo-checksum.json above {path}", file=sys.stderr)
        raise SystemExit(1)
    sums = json.loads(ck.read_text())
    rel = str(path.relative_to(crate))
    if rel not in sums.get("files", {}):
        print(f"FATAL: braille fixup: no checksum entry {rel} in {ck}", file=sys.stderr)
        raise SystemExit(1)
    sums["files"][rel] = hashlib.sha256(path.read_bytes()).hexdigest()
    ck.write_text(json.dumps(sums))


def main(root: str) -> int:
    base = Path(root)
    # Find the vendored cryoglyph text_render.rs (cargo vendor layout).
    # The braille cell image is cached under cosmic-text's glyph cache_key (font_id,
    # glyph_id, font_size), not the code point.  shortcut: when the resolved font has
    # no braille glyph at all every braille char shares glyph_id 0 and would collide on
    # one pattern; cosmic-text's fallback always lands braille on a covering font (distinct
    # glyph_ids) so this does not bite today.  Upgrade to fold the code point into the key
    # if a braille-less primary ever reaches this path without a covering fallback.
    candidates = list(base.glob("**/cryoglyph*/src/text_render.rs"))
    if not candidates:
        print("FATAL: braille fixup: no vendored cryoglyph/src/text_render.rs found",
              file=sys.stderr)
        return 1
    changed = 0
    for path in candidates:
        text = path.read_text()
        if "fn braille_mask(" in text:
            continue
        if OLD not in text:
            print(f"FATAL: braille fixup: anchor not found in {path}", file=sys.stderr)
            return 1
        # The original bound `image` to the owned SwashImage from get_image_uncached;
        # downstream reads image.content / image.placement and &image.data.  The
        # replacement binds `image` to a &SwashImage (ours or the cache's owned one via
        # image_owned), and those field reads work the same through a reference.
        text = text.replace(OLD, NEW, 1)
        text = text.rstrip() + "\n" + HELPER + "\n"
        path.write_text(text)
        # cargo verifies each vendored file against the crate's .cargo-checksum.json
        # (present even for this git dep), so re-stamp the edited file's sha256 or the
        # offline build aborts with a checksum mismatch.  Mirrors cosmic-widen-linux.py.
        restamp_checksum(path)
        changed += 1
        print(f"braille fixup: patched {path}", file=sys.stderr)
    if changed == 0:
        print("braille fixup: already applied", file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1] if len(sys.argv) > 1 else "."))
