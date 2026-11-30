#!/bin/bash
# r8_time diag.sh - (test only) why does a commit of the series change the
# speed with this runner's compilers?  For the base (m0) and one commit of
# the series (DIAG_F, default 1 = f1), with gcc and clang (and, on x86-64,
# clang without its cmov-to-branch conversion):
#   - the disassembly of lib/deflate_compress.c built with lb.py's flags,
#     in res/asm (to read off the runner);
#   - plain ldbench binaries timed alternately by mac_run.py on inputs.sh's
#     "real" files, small blocks first.
# No layout randomization here: the lb.py shards measure; this explains.
#
# Environment: R8_IN, R8_ROOT, R8_PLAN as in isal.sh; DIAG_F; DIAG_CFGS
# (mac_run.py's LEVEL:CHUNK list); DIAG_CCS (compiler commands to use
# instead of "gcc clang"; those that aren't installed are skipped).
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
TOP=$(git -C "$HERE" rev-parse --show-toplevel)
ROOT=${R8_ROOT:-${RUNNER_TEMP:-/tmp}/diag}
IN=${R8_IN:-${RUNNER_TEMP:-/tmp}/r8in}
SERIES=$(awk '$1 == "series" { print $2 }' "$HERE/${R8_PLAN:-plan.txt}")
SERIES=${SERIES:-2}
F=${DIAG_F:-1}
CFGS=${DIAG_CFGS:-1:1024 1:256 6:1024 1:0}
RES=$ROOT/res
mkdir -p "$RES/asm" "$ROOT/src"

: > "$RES/trees.txt"
for t in m0:$((SERIES + 1)) new:$((SERIES + 1 - F)); do
	n=${t%%:*}; k=${t##*:}
	mkdir -p "$ROOT/src/$n"
	git -C "$TOP" archive "HEAD~$k" | tar -x -C "$ROOT/src/$n"
	echo "$n $(git -C "$TOP" log --format='%h %s' -1 "HEAD~$k")" | tee -a "$RES/trees.txt"
done
CPU=$(lscpu | sed -n 's/^Model name: *//p' | head -n 1)
echo "machine $(uname -m); CPU $CPU; $(nproc) CPUs; gcc $(gcc -dumpfullversion); $(clang --version | head -n 1)" |
	tee "$RES/machine.txt"

CONFIGS=${DIAG_CCS:-gcc clang}
[ "$(uname -m)" != x86_64 ] || CONFIGS="$CONFIGS clang-nocmovconv"
{
for cfg in $CONFIGS; do
	cc=$cfg
	extra=
	if [ "$cfg" = clang-nocmovconv ]; then
		cc=clang; extra="-mllvm -x86-cmov-converter=false"
	fi
	command -v "$cc" > /dev/null || { echo "== $cfg: not installed"; continue; }
	d=$ROOT/$cfg; mkdir -p "$d"
	for n in m0 new; do
		# shellcheck disable=SC2086
		$cc -O2 -std=c11 -D_GNU_SOURCE -Wall -fvisibility=hidden $extra -I"$ROOT/src/$n" \
			-c "$ROOT/src/$n/lib/deflate_compress.c" -o "$d/dc-$n.o"
		objdump -d --no-show-raw-insn "$d/dc-$n.o" > "$RES/asm/$cfg-$n.txt"
		# shellcheck disable=SC2086
		$cc -O2 -std=c11 -D_GNU_SOURCE -Wall -fvisibility=hidden $extra -I"$ROOT/src/$n" \
			"$ROOT/src/$n"/lib/*.c "$ROOT/src/$n"/lib/x86/*.c "$ROOT/src/$n"/lib/arm/*.c \
			"$HERE/ldbench.c" -o "$d/ldbench-$n"
	done
	echo "== $cfg ($($cc --version | head -n 1)): new = f$F against m0"
	# shellcheck disable=SC2086
	python3 "$HERE/mac_run.py" "$d" 7 3 $CFGS -- "$IN"/real/* | grep -E '^(level|all|OUTPUT)'
done
} | tee "$RES/table.txt"

{
	echo "### f$F against the base, plain builds, $(uname -m)"
	echo
	sed 's/$/  /' "$RES/machine.txt"
	echo
	sed 's/^/- /' "$RES/trees.txt"
	echo
	echo '```'
	cat "$RES/table.txt"
	echo '```'
} > "$RES/summary.md"
[ -z "${GITHUB_STEP_SUMMARY:-}" ] || cat "$RES/summary.md" >> "$GITHUB_STEP_SUMMARY"
