# hcx2c.awk: compile .hcx transcripts (netbt/xport_fixture.c's format) into
# btfx_fx.inc, the btfx_fixtures[] table btfx.c includes (solnix, new code).
# One fixture per input file, in argument order: the first is btfx0. Fails
# (exit 1, nothing usable written) on a record that is not C/E, an odd
# number of hex digits, a non-hex digit, an E without +<ms>, or an event
# whose length byte does not match its size.
function fail(msg) { print FILENAME ":" FNR ": " msg > "/dev/stderr"; bad = 1; exit 1 }
function hexval(c) { return index("0123456789abcdef", tolower(c)) - 1 }
function emit_fx() {
	if (nf == 0) return
	printf "};\n"
	fxn[nf] = nrec; fxname[nf] = cur
}
FNR == 1 {
	emit_fx()
	nf++; nrec = 0; cur = FILENAME; sub(/.*\//, "", cur)
	printf "static const struct btfx_rec btfx_r%d[] = {\n", nf - 1
}
{
	line = $0
	sub(/#.*/, "", line)
	if (line ~ /^[ \t]*$/) next
	kind = substr(line, 1, 1); rest = substr(line, 2)
	if (kind != "C" && kind != "E") fail("not a C or E record")
	delta = 0
	if (kind == "E") {
		if (!match(rest, /^[ \t]*\+[0-9]+/)) fail("E without +<ms>")
		d = substr(rest, RSTART, RLENGTH); gsub(/[ \t+]/, "", d); delta = d + 0
		rest = substr(rest, RSTART + RLENGTH)
	}
	gsub(/[ \t]/, "", rest)
	n = length(rest)
	if (n < 4 || n % 2) fail("odd or short hex")
	bytes = ""
	for (i = 1; i <= n; i += 2) {
		hi = hexval(substr(rest, i, 1)); lo = hexval(substr(rest, i + 1, 1))
		if (hi < 0 || lo < 0) fail("not hex")
		bytes = bytes sprintf("0x%02x,", hi * 16 + lo)
		if (i == 3) len1 = hi * 16 + lo
		if (i == 5) len2 = hi * 16 + lo
	}
	if (kind == "E" && n / 2 != 2 + len1) fail("event length byte " len1 " but " n / 2 " bytes")
	if (kind == "C" && n / 2 != 3 + len2) fail("command length byte " len2 " but " n / 2 " bytes")
	printf "\t{ '%s', %d, %d, %d, (const uint8_t []){ %s } },\n", kind, FNR, delta, n / 2, bytes
	nrec++
}
END {
	if (bad) exit 1
	emit_fx()
	printf "static const struct btfx_fx btfx_fixtures[] = {\n"
	for (f = 1; f <= nf; f++)
		printf "\t{ \"%s\", btfx_r%d, %d },\n", fxname[f], f - 1, fxn[f]
	printf "};\n"
}
