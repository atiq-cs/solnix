# mkpdf.py <out.pdf> -- write the one-page test PDF the GTK 3 batch's in-build checks read (poppler, evince): a 200x100 pt page
# with a red 50x50 square at (10,10) and the word "solnix" in the base-14 Helvetica (no embedded font, so text extraction needs
# no font file). The xref table carries the real byte offsets, so no reader takes its broken-file repair path.
import sys

content = b"1 0 0 rg 10 10 50 50 re f BT /F1 24 Tf 80 40 Td (solnix) Tj ET"
objs = [
    b"<< /Type /Catalog /Pages 2 0 R >>",
    b"<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
    b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 100] /Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> >>",
    b"<< /Length %d >>\nstream\n" % len(content) + content + b"\nendstream",
    b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
]

# Each object at a recorded offset, then the cross-reference table that points at them.
pdf = bytearray(b"%PDF-1.4\n")
offsets = []
for n, body in enumerate(objs, 1):
    offsets.append(len(pdf))
    pdf += b"%d 0 obj\n" % n + body + b"\nendobj\n"
xref = len(pdf)
pdf += b"xref\n0 %d\n0000000000 65535 f \n" % (len(objs) + 1)
for off in offsets:
    pdf += b"%010d 00000 n \n" % off
pdf += b"trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n" % (len(objs) + 1, xref)

with open(sys.argv[1], "wb") as f:
    f.write(pdf)
