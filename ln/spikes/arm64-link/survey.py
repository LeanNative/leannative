#!/usr/bin/env python3
"""Compile toolchain modules (Init, Std) with lean-silicon and list every lean.h inline the objects leave undefined.
usage: survey.py SPIKE_DIR TOOLCHAIN_PREFIX LEAN_SRC LAKE_TOOLCHAIN_ID OUT_DIR JOBS PKG...
SPIKE_DIR holds lean-silicon/ (built) and driver/. Objects go to OUT_DIR/o, one per module; the names go to
OUT_DIR/missing-inlines.txt: undefined in some object, defined in none, and a `static inline` of lean.h.
JOBS 0 compiles nothing and lists the names from the objects already in OUT_DIR/o."""
import json, os, subprocess, sys, time
from concurrent.futures import ThreadPoolExecutor
from gen_shim import inlines
S, F, SRC, TC, OUT, JOBS, *PKGS = sys.argv[1:]
LS = f"{S}/lean-silicon/.lake/build/bin/lean-silicon"
env = dict(l.split("=", 1) for l in subprocess.check_output(["lake", f"+{TC}", "env", "env"], cwd=f"{S}/driver", text=True).splitlines() if "=" in l)
os.makedirs(f"{OUT}/o", exist_ok=True); os.makedirs(f"{OUT}/s", exist_ok=True)
mods = []
for p in PKGS:
    if os.path.isfile(f"{SRC}/{p}.lean"): mods.append(p)
    for d, _, fs in os.walk(f"{SRC}/{p}"):
        for f in fs:
            if f.endswith(".lean"):
                rel = os.path.relpath(os.path.join(d, f), SRC)[:-5]
                if os.path.isfile(f"{F}/lib/lean/{rel}.olean"): mods.append(rel.replace("/", "."))
def one(m):
    src = f"{SRC}/{m.replace('.', '/')}.lean"; o = f"{OUT}/o/{m}.o"; err = ""
    ismod = any(l.strip() == "module" for l in open(src).read(3000).splitlines()[:40])
    for asy in (True, False):
        st = f"{OUT}/s/{m}.{int(asy)}.json"
        json.dump({"name": m, "isModule": ismod, "importArts": {}, "dynlibs": [], "plugins": [], "options": {"Elab.async": asy}}, open(st, "w"))
        t = time.time()
        try: r = subprocess.run([LS, "--arch", "arm64", "--format", "macho64", "--platform", "macos", "--no-main", "--quiet", "--setup", st, "compile-file", src, o], env=env, capture_output=True, text=True, timeout=300)
        except subprocess.TimeoutExpired: err = "timeout"; continue
        if r.returncode == 0: return m, True, time.time() - t, ""
        err = " | ".join((r.stdout + r.stderr).strip().splitlines()[-3:])
    return m, False, 0, err
def symbols(flags, objs):
    """Symbol names nm prints for these objects, a thousand objects at a time."""
    out = set()
    for i in range(0, len(objs), 1000):
        r = subprocess.run(["xcrun", "nm", "-j", *flags, *objs[i:i+1000]], capture_output=True, text=True, check=True)
        out |= {l.strip() for l in r.stdout.splitlines() if l.startswith("_")}
    return out
if int(JOBS):
    t0 = time.time()
    with ThreadPoolExecutor(int(JOBS)) as ex: res = list(ex.map(one, sorted(mods)))
    bad = [(m, e) for m, ok, _, e in res if not ok]
    print(f"{len(res)} modules, {len(res)-len(bad)} compiled, {len(bad)} failed, wall {time.time()-t0:.0f}s, sum {sum(r[2] for r in res):.0f}s")
    for m, e in bad: print("FAIL", m, e[:300])
objs = [p for p in (f"{OUT}/o/{m}.o" for m in sorted(mods)) if os.path.isfile(p)]
missing = sorted((symbols(["-g", "-u"], objs) - symbols(["-g", "-U"], objs)) & {"_" + n for n in inlines(f"{F}/include/lean/lean.h")})
open(f"{OUT}/missing-inlines.txt", "w").write("".join(n + "\n" for n in missing))
print(f"{len(objs)} objects of {len(mods)} modules leave {len(missing)} lean.h inlines undefined: {OUT}/missing-inlines.txt")
