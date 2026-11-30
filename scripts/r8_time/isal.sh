#!/bin/bash
# r8_time isal.sh - (test only) level 1 of the series' base (m0), of its
# head (new) and of ISA-L on one hosted runner, timed interleaved in one
# process by isal_ab.c on inputs.sh's "real" files, with gcc and with clang.
# The lb.py shards measure the series precisely; this job only places ISA-L
# next to it on the same machine.
#
# Environment:
#   R8_IN     inputs.sh's output directory (default $RUNNER_TEMP/r8in)
#   R8_ROOT   work directory (default $RUNNER_TEMP/isal); results in res/
#   R8_PLAN   plan file whose "series N" gives the trees (default plan.txt):
#             m0 = HEAD~(N+1), new = HEAD~1
#   R8_CI     1 on a hosted runner: allows installing nasm with apt
#   ISAL_REV  intel/isa-l commit (default: the one the local runs are based on)
#   ISAL_SRC  an ISA-L source tree to use instead of cloning (local tests)
#   ISAL_LIB, ISAL_INC  a built ISA-L library and its include directory to
#             use instead of building one (local tests without nasm)
#   ISAL_TREES  the libdeflate trees as NAME:K (HEAD~K) words, instead of
#             "m0:N+1 new:1"; ISAL_CHUNKS  the block sizes (default "0 4096")
#   ISAL_CCS  the compilers for libdeflate (default "gcc clang"), e.g.
#             "gcc-13 gcc-14 clang-17"
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
TOP=$(git -C "$HERE" rev-parse --show-toplevel)
ROOT=${R8_ROOT:-${RUNNER_TEMP:-/tmp}/isal}
IN=${R8_IN:-${RUNNER_TEMP:-/tmp}/r8in}
SERIES=$(awk '$1 == "series" { print $2 }' "$HERE/${R8_PLAN:-plan.txt}")
SERIES=${SERIES:-2}
ISAL_REV=${ISAL_REV:-ef205fba51be041505d708fa982b7ba578c6e850}
RES=$ROOT/res
mkdir -p "$RES" "$ROOT/src"

# --- trees -------------------------------------------------------------
: > "$RES/trees.txt"
TREES=${ISAL_TREES:-m0:$((SERIES + 1)) new:1}
CHUNKS=${ISAL_CHUNKS:-0 4096}
CCS=${ISAL_CCS:-gcc clang}
SPECS=()
NAMES=
for t in $TREES; do
	n=${t%%:*}; k=${t##*:}
	mkdir -p "$ROOT/src/$n"
	git -C "$TOP" archive "HEAD~$k" | tar -x -C "$ROOT/src/$n"
	echo "$n $(git -C "$TOP" log --format='%h %s' -1 "HEAD~$k")" | tee -a "$RES/trees.txt"
	SPECS+=("$n=$ROOT/src/$n")
	NAMES="$NAMES|$n"
done

# --- ISA-L -------------------------------------------------------------
if [ -n "${ISAL_LIB:-}" ]; then
	LIB=$ISAL_LIB
	INC=${ISAL_INC:?}
	echo "isa-l: prebuilt $ISAL_LIB" | tee -a "$RES/trees.txt"
else
	if [ -n "${ISAL_SRC:-}" ]; then
		mkdir -p "$ROOT/isa-l"; cp -r "$ISAL_SRC"/. "$ROOT/isa-l/"
	else
		git clone -q https://github.com/intel/isa-l "$ROOT/isa-l"
		git -C "$ROOT/isa-l" checkout -q "$ISAL_REV"
	fi
	if [ "$(uname -m)" = x86_64 ] && ! command -v nasm > /dev/null && [ "${R8_CI:-}" = 1 ]; then
		sudo -n apt-get install -y -q nasm > /dev/null
	fi
	if ! make -C "$ROOT/isa-l" -f Makefile.unx -j"$(nproc)" lib > "$RES/isal-build.log" 2>&1; then
		tail -n 30 "$RES/isal-build.log"; exit 1
	fi
	LIB=$(find "$ROOT/isa-l" -name 'isa-l.a' | head -n 1)
	[ -n "$LIB" ] || { echo "no isa-l.a"; exit 1; }
	INC=$ROOT/isa-l/include
	echo "isa-l $ISAL_REV${ISAL_SRC:+ (from $ISAL_SRC)}" | tee -a "$RES/trees.txt"
fi

# --- time --------------------------------------------------------------
read -r CORE _ < <(python3 "$HERE/sysinfo.py" cpus)
CPU=$(lscpu | sed -n 's/^Model name: *//p' | head -n 1)
FLAGS=$(grep -m1 -E '^(flags|Features)' /proc/cpuinfo | tr ' ' '\n' |
	grep -x -E 'avx2|bmi2|avx512bw|avx512vbmi2|avx_vnni|sve|sve2|pmull' | tr '\n' ' ' || true)
{
	echo "machine $(uname -m); CPU $CPU; $(nproc) CPUs; of interest: ${FLAGS:-none}"
	for cc in $CCS; do
		echo "$cc: $($cc --version | head -n 1)"
	done
} | tee "$RES/machine.txt"
for cc in $CCS; do
	CC=$cc bash "$HERE/isal_mkab.sh" "$ROOT/ab-$cc" "$INC" "$LIB" "${SPECS[@]}"
	for chunk in $CHUNKS; do
		o=$RES/ab-$cc-$chunk.txt
		AB_CHUNK=$chunk AB_ISAL=1 AB_PERFILE=1 taskset -c "$CORE" "$ROOT/ab-$cc" 1 0.4 11 "$IN"/real/* > "$o"
		echo "== $cc, level 1, $([ $chunk = 0 ] && echo whole 2 MiB files || echo "blocks of $chunk bytes")"
		grep -E "^(level|isal$NAMES)" "$o"
	done
done

# --- summary -----------------------------------------------------------
{
	echo "### Level 1: base, series head and ISA-L on $(uname -m)"
	echo
	sed 's/$/  /' "$RES/machine.txt"
	echo
	sed 's/^/- /' "$RES/trees.txt"
	for cc in $CCS; do
		for chunk in $CHUNKS; do
			echo
			echo "**$cc, $([ $chunk = 0 ] && echo whole 2 MiB files || echo "blocks of $chunk bytes")** (MB/s, compression ratio, bytes out, speed and size relative to m0)"
			echo
			echo '```'
			cat "$RES/ab-$cc-$chunk.txt"
			echo '```'
		done
	done
} > "$RES/summary.md"
[ -z "${GITHUB_STEP_SUMMARY:-}" ] || cat "$RES/summary.md" >> "$GITHUB_STEP_SUMMARY"
