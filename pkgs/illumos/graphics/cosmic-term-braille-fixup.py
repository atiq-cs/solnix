#!/usr/bin/env python3
"""cosmic-term source fixup: draw Braille Patterns (U+2800-28FF) ourselves.

btm and htop plot their graphs in the Braille Patterns block (U+2800-28FF), and
no terminal font the maintainer likes carries that block.  cosmic-text then
falls back to a proportional font and the dots render wide and blocky.  wezterm
avoids this by drawing braille itself (its custom_block_glyphs), bypassing the
font; this fixup does the same, so the terminal keeps whatever font the user set
and braille stays crisp and cell-filled.

WHERE THIS HOOKS, AND WHY HERE.  solnix wraps cosmic-term with
ICED_BACKEND=tiny-skia (cosmic.nix; the wgpu backend panics with no GPU backend
on illumos), so every terminal glyph is rasterized by iced_tiny_skia, not by the
wgpu text renderer (cryoglyph).  The render loop is iced_tiny_skia's
`fn draw()` in src/text.rs: it walks the cosmic-text Buffer's layout runs and for
each glyph rasterizes from the font via the SwashCache, then blits the pixmap.
This fixup inserts, at the top of that loop, a check that recovers the original
code point from run.text[glyph.start..glyph.end]; for a braille code point it
synthesizes the 2x4 dot grid as a tiny-skia pixmap and blits it directly in the
cell, then skips the font path.

NB: run this as the cosmic-term cargoApp `prep` hook, with $PWD at the unpacked
cosmic-term source; the vendored iced_tiny_skia crate lives under vendor/.
"""
import sys
from pathlib import Path
import hashlib
import json

# The braille blit, inserted at the top of draw()'s inner `for glyph` loop,
# before the existing glyph_cache.allocate() path.  It draws the Unicode braille
# dot grid (2 columns x 4 rows) as solid discs filled to the terminal cell and
# then `continue`s, so the font glyph for that cell is never rasterized.
#
# Unicode braille bit -> (column, row) in a 2-wide x 4-tall grid:
#   0x01 dot1 (0,0)  0x08 dot4 (1,0)
#   0x02 dot2 (0,1)  0x10 dot5 (1,1)
#   0x04 dot3 (0,2)  0x20 dot6 (1,2)
#   0x40 dot7 (0,3)  0x80 dot8 (1,3)
#
# The dot alpha mask is converted to premultiplied tiny-skia pixels through the
# SAME ColorU8::from_rgba(b, g, r, alpha).premultiply() convention the font-mask
# branch of GlyphCache::allocate uses, so braille composites identically to text.
BRAILLE_HOOK = r'''            // Draw Braille Patterns (U+2800..=U+28FF) ourselves, cell-filled, instead of
            // from the font: a terminal font rarely carries braille and the fallback
            // renders it wide and blocky.  See the fixup header for why this lives here.
            if let Some(ch) = run
                .text
                .get(glyph.start..glyph.end)
                .and_then(|s| s.chars().next())
            {
                let cp = ch as u32;
                if (0x2800..=0x28FF).contains(&cp) {
                    let scale = transformation.scale_factor();
                    let cell_w = (glyph.w * scale).round().max(1.0) as u32;
                    let cell_h = (run.line_height * scale).round().max(1.0) as u32;
                    // Ascent above the baseline, matching how the font path offsets a
                    // glyph (placement.top); 0.8 * font_size tracks a typical cell top.
                    let top = (glyph.font_size * scale * 0.8).round() as i32;
                    let draw_color = glyph.color_opt.map(from_color).unwrap_or(color);
                    if let Some(pixmap) = braille_pixmap(cp, draw_color, cell_w, cell_h) {
                        let opacity = color.a
                            * glyph
                                .color_opt
                                .map(|c| c.a() as f32 / 255.0)
                                .unwrap_or(1.0);
                        pixels.draw_pixmap(
                            physical_glyph.x,
                            physical_glyph.y - top
                                + (run.line_y * scale).round() as i32,
                            pixmap.as_ref(),
                            &tiny_skia::PixmapPaint {
                                opacity,
                                ..tiny_skia::PixmapPaint::default()
                            },
                            tiny_skia::Transform::identity(),
                            clip_mask,
                        );
                    }
                    continue;
                }
            }

'''

# The braille_pixmap helper, appended to iced_tiny_skia's text.rs.
HELPER = r'''
/// Rasterize a Braille Patterns code point (U+2800..=U+28FF) into a cell-sized
/// premultiplied tiny-skia pixmap, filling the set dots as solid squares in
/// `color`.  `cell_w`/`cell_h` are the physical pixel size of a terminal cell.
/// Returns None for a non-braille code point or a degenerate cell.
fn braille_pixmap(cp: u32, color: Color, cell_w: u32, cell_h: u32) -> Option<tiny_skia::Pixmap> {
    if !(0x2800..=0x28FF).contains(&cp) || cell_w == 0 || cell_h == 0 {
        return None;
    }
    let bits = (cp - 0x2800) as u8;
    let w = cell_w;
    let h = cell_h;

    let col_w = w as f32 / 2.0;
    let row_h = h as f32 / 4.0;
    // Each set dot is a centered square sized to a fraction of the sub-cell so
    // adjacent dots stay visually separate, as in a physical braille cell.
    let dot = (col_w.min(row_h) * 0.62).max(1.0);

    let [r, g, b, _a] = color.into_rgba8();
    let fill: u32 = bytemuck::cast(
        tiny_skia::ColorU8::from_rgba(b, g, r, 0xFF).premultiply(),
    );

    let mut data = vec![0u32; (w * h) as usize];

    // Bit -> (col, row).  Index 0..=3 are dots 1,2,3,7 (col 0); 4..=7 are 4,5,6,8 (col 1).
    const DOTS: [(u8, i32, i32); 8] = [
        (0x01, 0, 0), (0x02, 0, 1), (0x04, 0, 2), (0x40, 0, 3),
        (0x08, 1, 0), (0x10, 1, 1), (0x20, 1, 2), (0x80, 1, 3),
    ];
    for &(mask, c, row) in DOTS.iter() {
        if bits & mask == 0 {
            continue;
        }
        let cx = (c as f32 + 0.5) * col_w;
        let cy = (row as f32 + 0.5) * row_h;
        let x0 = (cx - dot / 2.0).round().max(0.0) as i32;
        let y0 = (cy - dot / 2.0).round().max(0.0) as i32;
        let x1 = (x0 + dot.round() as i32).min(w as i32);
        let y1 = (y0 + dot.round() as i32).min(h as i32);
        for y in y0..y1 {
            for x in x0..x1 {
                data[(y * w as i32 + x) as usize] = fill;
            }
        }
    }

    let bytes: &[u8] = bytemuck::cast_slice(&data);
    tiny_skia::Pixmap::from_vec(bytes.to_vec(), tiny_skia::IntSize::from_wh(w, h)?)
}
'''

# Anchor: the top of draw()'s inner `for glyph in run.glyphs` loop.  The braille
# hook goes immediately after the loop opens, before the physical_glyph binding
# used by the existing font path (we recompute nothing it needs).
ANCHOR = """    for run in buffer.layout_runs() {
        for glyph in run.glyphs {
            let physical_glyph = glyph.physical(
                (position.x, position.y),
                transformation.scale_factor(),
            );
"""

REPLACEMENT = """    for run in buffer.layout_runs() {
        for glyph in run.glyphs {
            let physical_glyph = glyph.physical(
                (position.x, position.y),
                transformation.scale_factor(),
            );

""" + BRAILLE_HOOK


def restamp_checksum(path: Path) -> None:
    """Update path's sha256 in its vendored crate's .cargo-checksum.json.

    The crate root is the nearest directory at or above path that holds a
    .cargo-checksum.json; the file key is path relative to that root.  cargo
    verifies every vendored file (git deps included) against this manifest, so an
    edited file must be re-stamped or the offline build aborts on a mismatch.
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
    # The terminal grid renders through iced_tiny_skia (ICED_BACKEND=tiny-skia),
    # whose glyph loop is in src/text.rs.  Patch the vendored copy.
    candidates = list(base.glob("**/iced_tiny_skia*/src/text.rs"))
    if not candidates:
        print("FATAL: braille fixup: no vendored iced_tiny_skia*/src/text.rs found",
              file=sys.stderr)
        return 1
    changed = 0
    for path in candidates:
        text = path.read_text()
        if "fn braille_pixmap(" in text:
            continue
        if ANCHOR not in text:
            print(f"FATAL: braille fixup: draw() loop anchor not found in {path}",
                  file=sys.stderr)
            return 1
        text = text.replace(ANCHOR, REPLACEMENT, 1)
        text = text.rstrip() + "\n" + HELPER + "\n"
        path.write_text(text)
        restamp_checksum(path)
        changed += 1
        print(f"braille fixup: patched {path}", file=sys.stderr)
    if changed == 0:
        print("braille fixup: already applied", file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1] if len(sys.argv) > 1 else "."))
