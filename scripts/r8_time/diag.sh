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
# DIAG_BASE_F: compare against that commit of the series instead of the base;
# DIAG_TREES: the two trees as "m0:K new:K" (HEAD~K) instead
for t in ${DIAG_TREES:-m0:$((SERIES + 1 - ${DIAG_BASE_F:-0})) new:$((SERIES + 1 - F))}; do
	n=${t%%:*}; k=${t##*:}
	mkdir -p "$ROOT/src/$n"
	git -C "$TOP" archive "HEAD~$k" | tar -x -C "$ROOT/src/$n"
	echo "$n $(git -C "$TOP" log --format='%h %s' -1 "HEAD~$k")" | tee -a "$RES/trees.txt"
done
CPU=$(lscpu | sed -n 's/^Model name: *//p' | head -n 1)
# (what the VM shows of the CPU: the gather check depends on it)
{ grep -m1 -E '^flags' /proc/cpuinfo; grep -m1 -E '^cpu family' /proc/cpuinfo; grep -m1 -E '^model[[:space:]]*:' /proc/cpuinfo; grep -m1 -E '^stepping' /proc/cpuinfo; grep -m1 -E '^microcode' /proc/cpuinfo; } > "$RES/cpuflags.txt" 2>/dev/null || true
echo "machine $(uname -m); CPU $CPU; $(nproc) CPUs; gcc $(gcc -dumpfullversion); $(clang --version | head -n 1)" |
	tee "$RES/machine.txt"

CONFIGS=${DIAG_CCS:-gcc clang}
[ "$(uname -m)" != x86_64 ] || [ "${DIAG_NOCMOV:-1}" = 0 ] || CONFIGS="$CONFIGS clang-nocmovconv"
# 32-bit builds: CC-m32 (x86) and armhf (static, run by a 64-bit Arm kernel
# if it can).  Their compilers are installed here, on a hosted runner only.
if [ -n "${GITHUB_ACTIONS:-}" ]; then
	case " $CONFIGS " in *-m32\ *)
		sudo apt-get -qq update
		for pkg in gcc-multilib gcc-12-multilib gcc-14-multilib; do
			sudo apt-get -qq install -y $pkg || echo "(no $pkg)"
		done ;;
	esac
	case " $CONFIGS " in *\ armhf*) sudo apt-get -qq update; sudo apt-get -qq install -y gcc-arm-linux-gnueabihf ;; esac
fi
{
for cfg in $CONFIGS; do
	cc=$cfg
	extra=
	case $cfg in
	clang-nocmovconv) cc=clang; extra="-mllvm -x86-cmov-converter=false" ;;
	*-m32) cc=${cfg%-m32}; extra="-m32" ;;
	armhf) cc=arm-linux-gnueabihf-gcc; extra="-static" ;;
	# controls for a 32-bit Arm result: no fortify or stack protector,
	# other function alignment, Arm instead of Thumb-2 code, -O3, clang
	armhf-plain) cc=arm-linux-gnueabihf-gcc; extra="-static -U_FORTIFY_SOURCE -fno-stack-protector" ;;
	armhf-align) cc=arm-linux-gnueabihf-gcc; extra="-static -falign-functions=64" ;;
	armhf-arm) cc=arm-linux-gnueabihf-gcc; extra="-static -marm" ;;
	armhf-O3) cc=arm-linux-gnueabihf-gcc; extra="-static -O3" ;;
	armhf-clang) cc=clang; extra="--target=arm-linux-gnueabihf -static" ;;
	esac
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
	echo "== $cfg ($($cc --version | head -n 1)): new = f$F against f${DIAG_BASE_F:-0} (shown as m0)"
	# shellcheck disable=SC2086
	"$d/ldbench-m0" -T > /dev/null 2>&1 || { echo "   (its binaries don't run here)"; continue; }
	python3 "$HERE/mac_run.py" "$d" 7 3 $CFGS -- "$IN"/real/* | tee "$RES/full-$cfg.txt" | grep -E '^(level|all|OUTPUT)'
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
