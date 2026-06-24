#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0
#
# run-tests.sh - fast local checks for the no-FSGSBASE switcher change.
# Needs only a C compiler + binutils (no kernel tree).
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
CC="${CC:-cc}"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

echo "== 1/3  syntax: assemble the new switcher sequences =="
"$CC" -c "$here/syntax_test.S" -o "$work/syntax_test.o"
echo "   OK: assembled"

echo "== 2/3  encodings: confirm the real instructions are present =="
if command -v objdump >/dev/null 2>&1; then
	objdump -d "$work/syntax_test.o" \
		| grep -Eiq 'rdgsbase' && echo "   OK: rdgsbase present (fast path)"
	objdump -d "$work/syntax_test.o" \
		| grep -Eiq 'wrmsr'    && echo "   OK: wrmsr present (fallback path)"
	# push/pop balance per function
	bad=0
	for fn in test_site1_umod_to_smod test_site2_smod_to_umod; do
		dis="$(objdump -d "$work/syntax_test.o" | awk "/<$fn>:/{f=1;next} /^[0-9a-f]+ </{f=0} f")"
		np="$(printf '%s\n' "$dis" | grep -c 'push' || true)"
		no="$(printf '%s\n' "$dis" | grep -c 'pop'  || true)"
		[ "$np" = "$no" ] && echo "   OK: $fn push==pop ($np)" || { echo "   FAIL: $fn push=$np pop=$no"; bad=1; }
	done
	[ "$bad" = 0 ] || exit 1
else
	echo "   (objdump not found; skipping encoding check)"
fi

echo "== 3/3  logic: fallback == FSGSBASE fast path + register preservation =="
"$CC" -O2 -o "$work/logic_test" "$here/logic_test.c"
"$work/logic_test"

echo
echo "ALL TESTS PASSED"
