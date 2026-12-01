#!/bin/bash
# r8_time btlab.sh - (test only) the Huffman tree builder lab (btlab.c, which
# is generated: the base's build_tree() and compute_length_counts() next to
# several spellings of the series') built with each of this machine's
# compilers and run on inputs.sh's "real" files.  Prints, per compiler, the
# time per tree of each variant for four chunk sizes, and keeps each
# compiler's assembly in res/asm.
#
# Environment: R8_IN, R8_ROOT as in isal.sh; LAB_CCS (compiler commands;
# those that aren't installed are skipped); LAB_ROUNDS.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=${R8_ROOT:-${RUNNER_TEMP:-/tmp}/btlab}
IN=${R8_IN:-${RUNNER_TEMP:-/tmp}/r8in}
RES=$ROOT/res
mkdir -p "$RES/asm"
if [ "$(uname -s)" = Darwin ]; then
	CPU=$(sysctl -n machdep.cpu.brand_string)
else
	CPU=$(lscpu | sed -n 's/^Model name: *//p' | head -n 1)
fi
echo "machine $(uname -m); CPU $CPU" | tee "$RES/machine.txt"
PIN=
! command -v taskset > /dev/null || PIN="taskset -c 2"
{
for cc in ${LAB_CCS:-gcc clang}; do
	command -v "$cc" > /dev/null || { echo "== $cc: not installed"; continue; }
	"$cc" -O2 -std=c11 -o "$ROOT/btlab-$cc" "$HERE/btlab.c"
	"$cc" -O2 -std=c11 -S -o "$RES/asm/btlab-$cc.s" "$HERE/btlab.c"
	echo "== $cc ($("$cc" --version | head -n 1))"
	$PIN "$ROOT/btlab-$cc" "${LAB_ROUNDS:-30}" 256,1024,4096,65536 "$IN"/real/*
done
} | tee "$RES/table.txt"
{
	echo "### Huffman tree builder lab, $(uname -m)"
	echo
	sed 's/$/  /' "$RES/machine.txt"
	echo
	echo '```'
	cat "$RES/table.txt"
	echo '```'
} > "$RES/summary.md"
[ -z "${GITHUB_STEP_SUMMARY:-}" ] || cat "$RES/summary.md" >> "$GITHUB_STEP_SUMMARY"
