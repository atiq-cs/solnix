#!/bin/bash
# SPDX-License-Identifier: MIT
# trace-none.sh -- for each NONE file of the licence audit, find the commit that created it in torvalds/linux
# and whether that commit's diff moved MIT-licensed text into it (the file was split from an MIT parent).
# usage: trace-none.sh LINUX_BARE_GIT NONE_LIST(paths relative to drivers/gpu/drm/nouveau)
# Output, one line per file: path <TAB> creating commit <TAB> author date <TAB> verdict
#   verdict SPLIT-FROM-MIT <parent>: the creating commit removed lines from an MIT-noticed file in the same
#           commit that match >= half of the new file's non-blank lines;
#   NEW-IN-MIT-SERIES: no parent matched; of the creating commit's other new nouveau files, at least one
#           carries an MIT notice and none carries any other licence notice;
#   UNKNOWN: neither (a human must look).
set -u
G=$1 L=$2
P=drivers/gpu/drm/nouveau
while read -r f; do
	c=$(git -C "$G" log --diff-filter=A --format=%H -1 master -- "$P/$f" 2>/dev/null)
	if [ -z "$c" ]; then
		printf '%s\t-\t-\tUNKNOWN (no creating commit)\n' "$f"
		continue
	fi
	d=$(git -C "$G" log -1 --format=%as "$c")
	new=$(git -C "$G" show "$c:$P/$f" | grep -v '^[[:space:]]*$' | sort -u)
	n=$(printf '%s\n' "$new" | wc -l)
	best="" bestn=0
	# Files the same commit modified or deleted: candidates for the parent.
	for p in $(git -C "$G" show --format= --name-only --diff-filter=MD "$c" -- "$P"); do
		removed=$(git -C "$G" show --format= "$c" -- "$p" | grep '^-[^-]' | sed 's/^-//' | grep -v '^[[:space:]]*$' | sort -u)
		m=$(comm -12 <(printf '%s\n' "$new") <(printf '%s\n' "$removed") | wc -l)
		if [ "$m" -gt "$bestn" ]; then best=$p bestn=$m; fi
	done
	if [ -n "$best" ] && [ $((bestn * 2)) -ge "$n" ]; then
		# The parent counts as MIT if it carried the notice then, or carries it at v6.18.55 (b7019ac550eb
		# added MIT SPDX lines to 277 nouveau files that had no notice, the parents of several splits).
		if { git -C "$G" show "$c^:$best"; git -C "$G" show "v6.18.55:$best" 2>/dev/null; } | \
		    grep -q -e 'Permission is hereby granted' -e 'SPDX-License-Identifier: MIT'; then
			printf '%s\t%s\t%s\tSPLIT-FROM-MIT %s (%s/%s lines)\n' "$f" "${c:0:12}" "$d" "${best#"$P"/}" "$bestn" "$n"
			continue
		fi
	fi
	# Sibling files the same commit added: MIT-noticed, other-noticed (any licence word or a GPL
	# marker), or no notice at all (more headers like this one, which say nothing either way).
	others=$(git -C "$G" show --format= --name-only --diff-filter=A "$c" -- "$P" | grep -v "^$P/$f$")
	mit=0 other=0 tot=0
	for o in $others; do
		tot=$((tot + 1))
		h=$(git -C "$G" show "$c:$o" | head -30)
		if printf '%s\n' "$h" | grep -q -e 'Permission is hereby granted' -e 'SPDX-License-Identifier: MIT'; then
			mit=$((mit + 1))
		elif printf '%s\n' "$h" | grep -q -i -e 'SPDX-License-Identifier' -e 'General Public License' -e 'licen[cs]e'; then
			other=$((other + 1))
		fi
	done
	if [ "$mit" -gt 0 ] && [ "$other" -eq 0 ]; then
		printf '%s\t%s\t%s\tNEW-IN-MIT-SERIES (%s/%s sibling files MIT, rest no notice)\n' "$f" "${c:0:12}" "$d" "$mit" "$tot"
	else
		printf '%s\t%s\t%s\tUNKNOWN (best parent %s %s/%s, siblings MIT %s other-licence %s of %s)\n' "$f" "${c:0:12}" \
		    "$d" "${best#"$P"/}" "$bestn" "$n" "$mit" "$other" "$tot"
	fi
done < "$L"
