#!/bin/bash
# r8_time mac.sh - (test only) the series' base (m0) and head (new) on a
# macOS runner, where lb.py's linker scripts and the ISA-L job's objcopy
# don't apply: one plain ldbench binary per tree (the system compiler,
# lb.py's flags), run alternately on inputs.sh's "real" files by mac_run.py.
# No layout randomization and no pinning, so read the result as a rough
# factor, not to the percent.  (Also runs on Linux, for local tests.)
#
# Environment: R8_IN, R8_ROOT, R8_PLAN as in isal.sh; CC (default cc);
# MAC_TREES  the trees as NAME:K (HEAD~K) words, instead of "m0:N+1 new:1";
# MAC_CFGS   mac_run.py's LEVEL:CHUNK list (default "1:0 1:4096 6:0");
# MAC_SET    the input directory under R8_IN (default real).
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
TOP=$(git -C "$HERE" rev-parse --show-toplevel)
ROOT=${R8_ROOT:-${RUNNER_TEMP:-/tmp}/mac}
IN=${R8_IN:-${RUNNER_TEMP:-/tmp}/r8in}
SERIES=$(awk '$1 == "series" { print $2 }' "$HERE/${R8_PLAN:-plan.txt}")
SERIES=${SERIES:-2}
CC=${CC:-cc}
RES=$ROOT/res
mkdir -p "$RES" "$ROOT/src"

: > "$RES/trees.txt"
for t in ${MAC_TREES:-m0:$((SERIES + 1)) new:1}; do
	n=${t%%:*}; k=${t##*:}
	mkdir -p "$ROOT/src/$n"
	git -C "$TOP" archive "HEAD~$k" | tar -x -C "$ROOT/src/$n"
	echo "$n $(git -C "$TOP" log --format='%h %s' -1 "HEAD~$k")" | tee -a "$RES/trees.txt"
	$CC -O2 -std=c11 -D_GNU_SOURCE -Wall -fvisibility=hidden -I"$ROOT/src/$n" \
		"$ROOT/src/$n"/lib/*.c "$ROOT/src/$n"/lib/x86/*.c "$ROOT/src/$n"/lib/arm/*.c \
		"$HERE/ldbench.c" -o "$ROOT/ldbench-$n"
done

if [ "$(uname)" = Darwin ]; then
	CPU=$(sysctl -n machdep.cpu.brand_string); NC=$(sysctl -n hw.ncpu)
else
	CPU=$(lscpu | sed -n 's/^Model name: *//p' | head -n 1); NC=$(nproc)
fi
echo "machine $(uname -sm); CPU $CPU; $NC CPUs; $($CC --version | head -n 1)" | tee "$RES/machine.txt"
python3 "$HERE/mac_run.py" "$ROOT" 9 5 ${MAC_CFGS:-1:0 1:4096 6:0} -- "$IN"/${MAC_SET:-real}/* | tee "$RES/table.txt"

{
	echo "### ${MAC_CFGS:-1:0 1:4096 6:0} (${MAC_SET:-real}): base and series head on $(uname -sm)"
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
