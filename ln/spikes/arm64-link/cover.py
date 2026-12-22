#!/usr/bin/env python3
"""How much of each module the test programs link and run.
usage: cover.py PROFDATA EXE[,EXE...] OBJ...
Counts the functions in each lean-silicon object, those that survive dead stripping in at least one EXE, and those
entered at least once. The last figure comes from a clang build of the same modules' C with profile counters, given the
same inputs, because lean-silicon has no instrumentation; the functions have the same names in both."""
import os, re, subprocess, sys
prof, exes, *objs = sys.argv[1:]
def text(p):
    out = subprocess.check_output(["xcrun", "nm", p], text=True, stderr=subprocess.DEVNULL)
    return {f[2] for f in (l.split() for l in out.splitlines()) if len(f) == 3 and f[1] in "Tt"}
live = set().union(*(text(e) for e in exes.split(",")))
ran = set()
show = subprocess.check_output(["xcrun", "llvm-profdata", "show", "--all-functions", "--counts", prof], text=True)
for name, count in re.findall(r"^  (\S.*):\n    Hash: .*\n    Counters: .*\n    Function count: (\d+)", show, re.M):
    if int(count): ran.add("_" + re.split(r"[:;]", name)[-1])
rows = [(os.path.basename(o)[:-2].replace("_", "."), text(o)) for o in objs]
def row(n, fs): print(f"{n:22} {len(fs):5} functions, {len(fs & live):4} linked, {len(fs & ran):4} run")
for n, fs in rows: row(n, fs)
row("LeanNative, all", set().union(*(fs for n, fs in rows if n.startswith("LeanNative."))))
