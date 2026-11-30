/*
 * isal_ab.c - interleaved A/B timing of several libdeflate builds, plus ISA-L, in one process
 * (test-only; built by isal_mkab.sh, run by isal.sh).
 *
 * usage: ab LEVEL MIN_TIME_SECONDS MIN_ITERS FILE...
 *   AB_ISAL=1,2   also time these ISA-L levels as reference rows
 *   AB_PERFILE=1  print the per-file table as well
 *   AB_CHUNK=N    compress each file as independent N-byte blocks (each its own stream)
 *
 * Every variant is a complete copy of libdeflate's compressor with its API symbols renamed
 * (see isal_mkab.sh), so all of them live in this one binary.  For each file the variants are run
 * round-robin, so background load on the machine lands on all of them alike; the fastest run
 * of each is kept.  Each output is checked by decoding it with ISA-L's inflate.
 */
#define _GNU_SOURCE
#include <inttypes.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include "igzip_lib.h"

/* (only for builds with phase timers, which the hosted-runner jobs don't make) */
#if defined(__x86_64__) || defined(__i386__)
#  define AB_TSC()	__builtin_ia32_rdtsc()
#else
#  define AB_TSC()	0
#endif

struct libdeflate_compressor;
struct ab_variant {
	const char *name;
	struct libdeflate_compressor *(*alloc)(int level);
	size_t (*compress)(struct libdeflate_compressor *, const void *, size_t, void *, size_t);
	unsigned long long *phase; /* TSC ticks: [0] building codes, [1] writing blocks; or NULL */
};
extern const struct ab_variant ab_variants[];
extern const int ab_nvariants;

#define MAXE 24
#define MAXI 4000
#define MAXF 32

static struct entry {
	char name[48];
	const struct ab_variant *v; /* NULL: ISA-L */
	struct libdeflate_compressor *c;
	int isal_level;
	uint8_t *lbuf;
	uint32_t lbuf_size;
} E[MAXE];
static int ne;
static struct isal_zstream zs;
static struct inflate_state is;
static uint64_t t[MAXE][MAXI];
static uint64_t best[MAXE][MAXF], med[MAXE][MAXF];
/* fastest observed TSC ticks per phase, summed over files: parse, codes, write */
static double ph[MAXE][3];
static double phf[MAXE][MAXF]; /* per file: fastest match-finding ticks per byte */
/* hash of all of a variant's output, to tell which variants produce identical bytes */
static uint64_t outhash[MAXE];

static uint64_t
fnv1a(uint64_t h, const uint8_t *p, size_t n)
{
	size_t i;

	for (i = 0; i < n; i++)
		h = (h ^ p[i]) * 0x100000001b3ull;
	return h;
}
static size_t outsz[MAXE][MAXF], insz[MAXF];

static uint64_t
now_ns(void)
{
	struct timespec ts;

	clock_gettime(CLOCK_MONOTONIC, &ts);
	return (uint64_t)ts.tv_sec * 1000000000u + (uint64_t)ts.tv_nsec;
}

static int
cmp_u64(const void *a, const void *b)
{
	uint64_t x = *(const uint64_t *)a, y = *(const uint64_t *)b;

	return x < y ? -1 : x > y;
}

static size_t chunk; /* 0: whole file */

static size_t run1(struct entry *e, const uint8_t *in, size_t n, uint8_t *out, size_t cap);

static size_t
run(struct entry *e, const uint8_t *in, size_t n, uint8_t *out, size_t cap)
{
	size_t off, pos = 0;

	if (!chunk)
		return run1(e, in, n, out, cap);
	for (off = 0; off < n; off += chunk) {
		size_t r = run1(e, in + off, n - off < chunk ? n - off : chunk, out + pos, cap - pos);

		if (r == 0)
			return 0;
		pos += r;
	}
	return pos;
}

static size_t
run1(struct entry *e, const uint8_t *in, size_t n, uint8_t *out, size_t cap)
{
	if (e->v)
		return e->v->compress(e->c, in, n, out, cap);
	isal_deflate_stateless_init(&zs);
	zs.next_in = (uint8_t *)in;
	zs.avail_in = (uint32_t)n;
	zs.next_out = out;
	zs.avail_out = (uint32_t)cap;
	zs.end_of_stream = 1;
	zs.flush = NO_FLUSH;
	zs.level = (uint32_t)e->isal_level;
	zs.level_buf = e->lbuf;
	zs.level_buf_size = e->lbuf_size;
	if (isal_deflate_stateless(&zs) != COMP_OK || zs.avail_in != 0)
		return 0;
	return zs.total_out;
}

int
main(int argc, char **argv)
{
	static const uint32_t lb[4] = { ISAL_DEF_LVL0_DEFAULT, ISAL_DEF_LVL1_DEFAULT,
					ISAL_DEF_LVL2_DEFAULT, ISAL_DEF_LVL3_DEFAULT };
	int level, min_iters, i, f, nf;
	uint64_t min_ns;
	const char *isal = getenv("AB_ISAL");

	if (getenv("AB_CHUNK"))
		chunk = (size_t)atol(getenv("AB_CHUNK"));

	if (argc < 5) {
		fprintf(stderr, "usage: %s LEVEL MIN_TIME_SECONDS MIN_ITERS FILE...\n", argv[0]);
		return 2;
	}
	level = atoi(argv[1]);
	min_ns = (uint64_t)(atof(argv[2]) * 1e9);
	min_iters = atoi(argv[3]);
	nf = argc - 4;
	if (nf > MAXF)
		nf = MAXF;

	for (i = 0; i < ab_nvariants && ne < MAXE; i++, ne++) {
		/* AB_ONLY=name,name...: time only these variants (the others stay in the binary) */
		const char *only = getenv("AB_ONLY");

		if (only) {
			size_t l = strlen(ab_variants[i].name);
			const char *p = only;
			int found = 0;

			for (; *p; p += strcspn(p, ","), p += (*p == ',')) {
				if (strncmp(p, ab_variants[i].name, l) == 0 && (p[l] == ',' || p[l] == 0))
					found = 1;
			}
			if (!found) {
				ne--;
				continue;
			}
		}
		snprintf(E[ne].name, sizeof(E[ne].name), "%s", ab_variants[i].name);
		E[ne].v = &ab_variants[i];
		E[ne].c = ab_variants[i].alloc(level);
		if (!E[ne].c)
			return 1;
	}
	while (isal && *isal && ne < MAXE) {
		int l = atoi(isal);

		snprintf(E[ne].name, sizeof(E[ne].name), "isal-%d", l);
		E[ne].isal_level = l;
		E[ne].lbuf_size = lb[l];
		E[ne].lbuf = lb[l] ? malloc(lb[l]) : NULL;
		ne++;
		isal = strchr(isal, ',');
		if (isal)
			isal++;
	}

	for (f = 0; f < nf; f++) {
		FILE *fp = fopen(argv[4 + f], "rb");
		size_t n, cap;
		uint8_t *in, *out, *chk;
		uint64_t tot[MAXE] = { 0 };
		uint64_t pmin[MAXE][3];
		int it[MAXE] = { 0 }, busy;

		memset(pmin, 0xff, sizeof(pmin));

		if (!fp)
			return 1;
		fseek(fp, 0, SEEK_END);
		n = (size_t)ftell(fp);
		rewind(fp);
		in = malloc(n);
		cap = n + n / 2 + 65536; /* room for the overhead of tiny blocks */
		out = malloc(cap);
		chk = malloc(n);
		if (fread(in, 1, n, fp) != n)
			return 1;
		fclose(fp);
		memset(out, 0, cap);
		memset(chk, 0, n);
		insz[f] = n;

		for (i = 0; i < ne; i++) {
			size_t r = run(&E[i], in, n, out, cap);

			if (r == 0) {
				fprintf(stderr, "%s: compress failed on %s\n", E[i].name, argv[4 + f]);
				return 1;
			}
			outsz[i][f] = r;
			outhash[i] = fnv1a(outhash[i] ^ 0xcbf29ce484222325ull, out, r);
			{
				size_t ipos = 0, opos = 0;
				int bad = 0;

				while (opos < n && !bad) {
					size_t want = chunk && n - opos > chunk ? chunk : n - opos;

					isal_inflate_init(&is);
					is.next_in = out + ipos;
					is.avail_in = (uint32_t)(r - ipos);
					is.next_out = chk + opos;
					is.avail_out = (uint32_t)want;
					if (isal_inflate_stateless(&is) != ISAL_DECOMP_OK || is.total_out != want)
						bad = 1;
					ipos = (size_t)(is.next_in - out);
					opos += want;
				}
				if (!bad && (ipos != r || memcmp(chk, in, n) != 0))
					bad = 1;
				is.total_out = bad ? 0 : (uint32_t)n;
			}
			if (is.total_out != n && !getenv("AB_NOCHECK")) {
				fprintf(stderr, "%s: ROUND TRIP FAILED on %s\n", E[i].name, argv[4 + f]);
				return 1;
			}
		}
		do {
			busy = 0;
			for (i = 0; i < ne; i++) {
				uint64_t t0, dt, c0 = 0, c1;
				unsigned long long *pt = E[i].v ? E[i].v->phase : NULL;

				if ((it[i] >= min_iters && tot[i] >= min_ns) || it[i] >= MAXI)
					continue;
				busy = 1;
				if (pt) {
					pt[0] = pt[1] = 0;
					c0 = AB_TSC();
				}
				t0 = now_ns();
				if (run(&E[i], in, n, out, cap) != outsz[i][f])
					return 1;
				dt = now_ns() - t0;
				if (pt) {
					c1 = AB_TSC() - c0 - pt[0] - pt[1];
					if (c1 < pmin[i][0]) pmin[i][0] = c1;
					if (pt[0] < pmin[i][1]) pmin[i][1] = pt[0];
					if (pt[1] < pmin[i][2]) pmin[i][2] = pt[1];
				}
				t[i][it[i]++] = dt;
				tot[i] += dt;
			}
		} while (busy);
		for (i = 0; i < ne; i++) {
			qsort(t[i], (size_t)it[i], sizeof(uint64_t), cmp_u64);
			best[i][f] = t[i][0];
			med[i][f] = t[i][it[i] / 2];
			if (E[i].v && E[i].v->phase) {
				phf[i][f] = (double)pmin[i][0] / n;
				ph[i][0] += pmin[i][0];
				ph[i][1] += pmin[i][1];
				ph[i][2] += pmin[i][2];
			}
		}
		free(in);
		free(out);
		free(chk);
	}

	if (getenv("AB_PERFILE")) {
		printf("%-22s", "MB/s (ratio) per file");
		for (f = 0; f < nf; f++) {
			const char *b = strrchr(argv[4 + f], '/');

			printf(" %13.13s", b ? b + 1 : argv[4 + f]);
		}
		printf("\n");
		for (i = 0; i < ne; i++) {
			printf("%-22s", E[i].name);
			for (f = 0; f < nf; f++)
				printf(" %6.0f (%5.3f)", insz[f] * 1e3 / best[i][f],
				       (double)insz[f] / outsz[i][f]);
			printf("\n");
		}
		printf("\n");
	}
	if (getenv("AB_PERFILE") && atoi(getenv("AB_PERFILE")) > 1) {
		printf("%-22s", "match ticks/byte");
		for (f = 0; f < nf; f++) {
			const char *b = strrchr(argv[4 + f], '/');

			printf(" %8.8s", b ? b + 1 : argv[4 + f]);
		}
		printf("\n");
		for (i = 0; i < ne; i++) {
			if (!E[i].v || !E[i].v->phase)
				continue;
			printf("%-22s", E[i].name);
			for (f = 0; f < nf; f++)
				printf(" %8.2f", phf[i][f]);
			printf("\n");
		}
		printf("\n");
	}
	printf("%-22s %9s %7s %12s %8s %8s %7s %9s   %s\n", "level " "variant", "MB/s", "ratio", "bytes out",
	       "speed", "size", "med/bst", "out hash", "ticks/byte: match  codes  write");
	for (i = 0; i < ne; i++) {
		uint64_t ns = 0, mns = 0, ns0 = 0;
		size_t in_total = 0, out_total = 0, out0 = 0;

		for (f = 0; f < nf; f++) {
			ns += best[i][f];
			mns += med[i][f];
			ns0 += best[0][f];
			in_total += insz[f];
			out_total += outsz[i][f];
			out0 += outsz[0][f];
		}
		printf("%-22s %9.1f %7.3f %12zu %7.2fx %+7.2f%% %6.1f%%", E[i].name,
		       in_total * 1e3 / ns, (double)in_total / out_total, out_total,
		       (double)ns0 / ns, 100.0 * ((double)out_total / out0 - 1),
		       100.0 * ((double)mns / ns - 1));
		printf(" %9.8llx", (unsigned long long)(outhash[i] & 0xffffffff));
		if (E[i].v && E[i].v->phase)
			printf("   %17.3f %6.3f %6.3f", ph[i][0] / in_total, ph[i][1] / in_total,
			       ph[i][2] / in_total);
		printf("\n");
	}
	return 0;
}
