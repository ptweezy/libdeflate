#!/bin/bash
# r8_time isal_mkab.sh OUT ISAL_INCLUDE ISAL_LIB NAME=SRCDIR... - (test only) build isal_ab.c with one
# copy of libdeflate's compressor per NAME=SRCDIR and with ISA-L.  Each copy's objects are merged,
# its two API functions renamed to v_NAME_..., and everything else made local, so that the copies
# can't collide (GNU ld and objcopy).
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
out=$1; isal_inc=$2; isal_lib=$3; shift 3
CC=${CC:-gcc}
case $(uname -m) in
x86_64) cpu=x86/cpu_features ;;
aarch64 | arm64) cpu=arm/cpu_features ;;
*) echo "unsupported machine $(uname -m)" >&2; exit 1 ;;
esac
B=$out.d
mkdir -p "$B"
tab=$B/variants.c
{
	echo '#include <stddef.h>'
	echo 'struct libdeflate_compressor;'
	echo 'struct ab_variant { const char *name; struct libdeflate_compressor *(*alloc)(int);'
	echo '  size_t (*compress)(struct libdeflate_compressor *, const void *, size_t, void *, size_t);'
	echo '  unsigned long long *phase; };'
} > "$tab"
names=()
objs=()
for spec in "$@"; do
	name=${spec%%=*}; src=${spec#*=}
	sym=v_$(echo "$name" | tr -c 'A-Za-z0-9\n' '_')
	d=$B/$sym; mkdir -p "$d"
	# the flags of lb.py's objects, without -g
	for f in utils "$cpu" deflate_compress; do
		$CC -O2 -std=c11 -D_GNU_SOURCE -Wall -fvisibility=hidden -I"$src" \
			-c "$src/lib/$f.c" -o "$d/${f//\//_}.o"
	done
	ld -r -o "$d/all.o" "$d/utils.o" "$d/${cpu//\//_}.o" "$d/deflate_compress.o"
	objcopy --redefine-sym libdeflate_alloc_compressor="${sym}_alloc" \
		--redefine-sym libdeflate_deflate_compress="${sym}_compress" "$d/all.o"
	objcopy -G "${sym}_alloc" -G "${sym}_compress" "$d/all.o"
	echo "struct libdeflate_compressor *${sym}_alloc(int); size_t ${sym}_compress(struct libdeflate_compressor *, const void *, size_t, void *, size_t);" >> "$tab"
	names+=("$name:$sym")
	objs+=("$d/all.o")
done
{
	echo 'const struct ab_variant ab_variants[] = {'
	for n in "${names[@]}"; do echo "  { \"${n%%:*}\", ${n##*:}_alloc, ${n##*:}_compress, 0 },"; done
	echo '};'
	echo "const int ab_nvariants = ${#names[@]};"
} >> "$tab"
# (not a PIE: ISA-L's static library isn't built for one)
$CC -O2 -Wall -no-pie -I"$isal_inc" "$HERE/isal_ab.c" "$tab" "${objs[@]}" "$isal_lib" -o "$out"
echo "built $out with ${#names[@]} libdeflate variants ($CC)"
