#!/usr/bin/env python3
"""r8_time mac_run.py ROOT ROUNDS REPS CFG... -- FILE...  (test-only)

ROOT has one plain ldbench binary per tree (ldbench-m0, ldbench-new; see
mac.sh).  For every CFG = LEVEL:CHUNK, runs the two binaries on all the
files ROUNDS times, in alternating order, each run reporting the best of REPS
(`ldbench -x`), keeps each tree's minimum wall time per file, and prints
MB/s, the speed ratio and the compressed sizes.  There is no layout
randomization and no pinning here: read it as a rough factor.
"""
import math, os, subprocess, sys

root, rounds, reps = sys.argv[1], int(sys.argv[2]), sys.argv[3]
k = sys.argv.index('--')
cfgs, files = sys.argv[4:k], sorted(sys.argv[k + 1:])
trees = ['m0', 'new']


def run(tree, lvl, chunk):
    out = subprocess.run([os.path.join(root, 'ldbench-' + tree), '-x', '-l', lvl, '-s', chunk,
                          '-r', reps] + files, capture_output=True, text=True, check=True,
                         env=dict(os.environ, LDBENCH_QUIET='1')).stdout
    res = {}
    for line in out.splitlines():
        p = line.split()
        res[p[0]] = (float(p[2]), int(p[6]), p[7])
    return res


for cfg in cfgs:
    lvl, chunk = cfg.split(':')
    best, size, sig = {}, {}, {}
    for r in range(rounds):
        for t in (trees if r % 2 == 0 else trees[::-1]):
            for f, (ns, sz, h) in run(t, lvl, chunk).items():
                best[(t, f)] = min(best.get((t, f), 1e30), ns)
                size[(t, f)] = sz
                sig.setdefault((t, f), set()).add(h)
    unstable = sum(len(v) > 1 for v in sig.values())
    print('level %s, %s: MB/s (compressed bytes)' % (
        lvl, 'whole files' if chunk == '0' else 'blocks of %s bytes' % chunk))
    print('%-10s %18s %18s %8s %8s' % ('file', 'm0', 'new', 'speed', 'size'))
    logs = []
    for f in sorted({f for _, f in best}):
        a, b = best[('m0', f)], best[('new', f)]
        logs.append(math.log(a / b))
        print('%-10s %8.1f (%8d) %8.1f (%8d) %7.2fx %+7.2f%%' % (
            f, 1e3 / a, size[('m0', f)], 1e3 / b, size[('new', f)], a / b,
            100.0 * (size[('new', f)] / size[('m0', f)] - 1)))
    sa = sum(size[('m0', f)] for _, f in best if _ == 'm0')
    sb = sum(size[('new', f)] for _, f in best if _ == 'new')
    g = math.exp(sum(logs) / len(logs))
    print('%-10s %18s %18s %7.2fx %+7.2f%%  (geometric mean of the speeds, %+.2f%%; total size)' % (
        'all', '', '', g, 100.0 * (sb / sa - 1), 100.0 * (g - 1)))
    if unstable:
        print('OUTPUT NOT STABLE for %d (tree, file) pairs' % unstable)
    print()
    sys.stdout.flush()
