#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Build a zero-C, zero-C++, zero-GMP, zero-libuv native ARM64 Mach-O Lean 4 runtime
archive (`libLeanRtSilicon.a`) using `lean-silicon`.

Combines:
  1. `lean-silicon emit-mini-rt --allocator libc --exclude <mt-overrides>` (63 funcs:
     `lean_apply_1..16/n/m`, MT-safe `lean_*_once_cold`, `rt_malloc`/`rt_free` -> libc,
     `lean_alloc_*`, `lean_copy_sarray`, `lean_mk_string_from_bytes`, `lean_name_eq`, etc.)
  2. Verified `Mini/{Number,Array,Small,Hash,String}` compiled via `mini-print --json` +
     `lean-silicon compile-mini` (115 funcs: arbitrary-precision Nat/Int, Array/ByteArray,
     UTF-8 String, FNV/SipHash — zero GMP).
  3. Pure Lean 4 `Runtime/{Big,Utf8}.lean` compiled via `lean-silicon compile-file`
     (limbed big-integer arithmetic + formally specified UTF-8 codec).
  4. Pure Lean 4 `LeanNativeObjC/DarwinRt/{Core,Sync,PosixIO,StringsAndBig}.lean` compiled
     via `lean-silicon compile-file --no-init --no-main --no-boxed` (MT-aware RC free,
     `lean_mark_mt`/`lean_mark_persistent`, striped-mutex `ST.Ref`/Thunk, pthread
     `BaseMutex`/`Condvar`, libdispatch GCD `Task`/`Promise`, Darwin POSIX IO/FS/clock/CSPRNG,
     signed big-int div/mod/narrowing & string helpers — zero C, zero C++, zero libuv).

Usage:
  build_lean_rt_silicon.py <app_dir> <fw_lean_dir> <out_a> <platform> <lean_silicon> <toolchain> [strict]
"""

import hashlib
import os
import shutil
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor

MT_OVERRIDES = [
    "lean_dec_ref_cold",
    "lean_initialize_runtime_module",
    "lean_internal_panic_out_of_memory",
    "lean_internal_panic_overflow",
    "lean_internal_panic_unreachable",
    "lean_mark_persistent",
    "lean_st_ref_get",
    "lean_st_ref_put",
    "lean_st_ref_swap",
    "lean_st_ref_take",
    "lean_thunk_get_core",
]

MINI_PARTS = ["number", "array", "small", "hash", "string"]
DARWIN_RT_MODS = ["Core", "Sync", "PosixIO", "StringsAndBig", "Extras", "UvNet"]


def find_uniml_and_mini_print():
    uniml_dir = os.environ.get("UNIML_DIR", "").strip()
    if not uniml_dir:
        candidate = os.path.expanduser("~/.gemini/antigravity/scratch/port-4pr-stack/uniml")
        if os.path.isdir(candidate):
            uniml_dir = candidate
    mini_print = os.environ.get("MINI_PRINT", "").strip()
    if not mini_print and uniml_dir:
        mini_print = os.path.join(uniml_dir, ".lake", "build", "bin", "mini-print")
    return uniml_dir, mini_print


def file_sig(path):
    st = os.stat(path)
    return f"{path}:{st.st_size}:{st.st_mtime_ns}"


def compute_stamp(script_path, silicon, mini_print, uniml_dir, darwin_dir, platform, toolchain):
    h = hashlib.sha256()
    h.update(f"platform={platform}\ntoolchain={toolchain}\n".encode())
    h.update(f"mt_overrides={','.join(MT_OVERRIDES)}\n".encode())
    h.update(open(script_path, "rb").read())
    h.update(file_sig(silicon).encode())
    h.update(file_sig(mini_print).encode())
    for rel in ["Runtime/Big.lean", "Runtime/Utf8.lean"]:
        h.update(open(os.path.join(uniml_dir, rel), "rb").read())
    for m in ["FFI"] + DARWIN_RT_MODS:
        h.update(open(os.path.join(darwin_dir, f"{m}.lean"), "rb").read())
    return h.hexdigest()


def main():
    if len(sys.argv) < 7:
        sys.exit(
            "usage: build_lean_rt_silicon.py <app_dir> <fw_lean_dir> <out_a> "
            "<platform> <lean_silicon> <toolchain> [strict]"
        )

    app_dir = os.path.abspath(sys.argv[1])
    fw_lean_dir = os.path.abspath(sys.argv[2])
    out_a = os.path.abspath(sys.argv[3])
    platform = sys.argv[4]
    silicon = os.path.abspath(sys.argv[5])
    toolchain = os.path.abspath(sys.argv[6])
    strict = (len(sys.argv) > 7 and sys.argv[7] == "1")

    uniml_dir, mini_print = find_uniml_and_mini_print()
    darwin_dir = os.path.join(fw_lean_dir, "LeanNativeObjC", "DarwinRt")

    for req_label, req_path, is_exec in [
        ("UNIML_DIR/Runtime/Big.lean", os.path.join(uniml_dir, "Runtime", "Big.lean") if uniml_dir else "", False),
        ("UNIML_DIR/Runtime/Utf8.lean", os.path.join(uniml_dir, "Runtime", "Utf8.lean") if uniml_dir else "", False),
        ("MINI_PRINT", mini_print, True),
        ("DarwinRt/Core.lean", os.path.join(darwin_dir, "Core.lean"), False),
    ]:
        ok = os.path.isfile(req_path) and (not is_exec or os.access(req_path, os.X_OK))
        if not ok:
            msg = f"build_lean_rt_silicon.py: missing {req_label} ({req_path})"
            if strict:
                sys.exit(msg)
            sys.stderr.write(msg + " — skipping native RT\n")
            if os.path.exists(out_a):
                os.remove(out_a)
            return

    stamp_path = os.path.join(os.path.dirname(out_a), ".rt-silicon.stamp")
    stamp = compute_stamp(__file__, silicon, mini_print, uniml_dir, darwin_dir, platform, toolchain)
    if os.path.isfile(out_a) and os.path.isfile(stamp_path):
        if open(stamp_path).read().strip() == stamp:
            print(f"build_lean_rt_silicon.py: cached {out_a} ({os.path.getsize(out_a)} B)")
            return

    # Ensure `LeanNativeObjC.DarwinRt.FFI` .olean is up to date via Lake
    subprocess.run(["lake", "build", "LeanNativeObjC.DarwinRt.FFI"], cwd=app_dir, check=True, stdout=subprocess.DEVNULL)

    env_txt = subprocess.check_output(["lake", "env", "env"], cwd=app_dir, text=True)
    env = {}
    for line in env_txt.splitlines():
        if "=" in line:
            k, v = line.split("=", 1)
            env[k] = v
    env["PATH"] = os.path.join(toolchain, "bin") + ":" + env.get("PATH", "")

    common_flags = ["--arch", "arm64", "--format", "macho64", "--platform", platform, "--minos", "17.0", "--quiet"]
    tmp = tempfile.mkdtemp(prefix="lean-rt-silicon-")
    try:
        jobs = []

        # 1. Generic MiniRt (`--allocator libc` + MT overrides excluded)
        mini_rt_o = os.path.join(tmp, "mini_rt.o")
        jobs.append((
            "MiniRt",
            [silicon, *common_flags, "emit-mini-rt", "--allocator", "libc",
             "--exclude", ",".join(MT_OVERRIDES), mini_rt_o],
            mini_rt_o,
        ))

        # 2. Mini/{number,array,small,hash,string} via mini-print --json + compile-mini
        for part in MINI_PARTS:
            jpath = os.path.join(tmp, f"mini_{part}.json")
            opath = os.path.join(tmp, f"mini_{part}.o")
            with open(jpath, "w") as jf:
                subprocess.run([mini_print, "--json", part], stdout=jf, check=True)
            jobs.append((
                f"Mini.{part}",
                [silicon, *common_flags, "compile-mini", jpath, opath],
                opath,
            ))

        # 3. Pure Lean 4 Runtime/{Big,Utf8}.lean
        for rt_mod in ["Big", "Utf8"]:
            src = os.path.join(uniml_dir, "Runtime", f"{rt_mod}.lean")
            opath = os.path.join(tmp, f"rt_{rt_mod.lower()}.o")
            jobs.append((
                f"Runtime.{rt_mod}",
                [silicon, *common_flags, "--no-main", "--no-init", "--mod-name", f"Runtime.{rt_mod}",
                 "compile-file", src, opath],
                opath,
            ))

        # 4. Pure Lean 4 LeanNativeObjC.DarwinRt.{Core,Sync,PosixIO,StringsAndBig}
        for mod in DARWIN_RT_MODS:
            src = os.path.join(darwin_dir, f"{mod}.lean")
            opath = os.path.join(tmp, f"darwin_rt_{mod.lower()}.o")
            jobs.append((
                f"LeanNativeObjC.DarwinRt.{mod}",
                [silicon, *common_flags, "--no-init", "--no-main", "--no-boxed",
                 "--mod-name", f"LeanNativeObjC.DarwinRt.{mod}", "compile-file", src, opath],
                opath,
            ))

        def run_job(item):
            label, cmd, opath = item
            r = subprocess.run(cmd, cwd=app_dir, env=env, capture_output=True, text=True)
            if r.returncode != 0:
                raise RuntimeError(f"{label} compile failed:\n{r.stdout}\n{r.stderr}")
            return (label, opath)

        max_workers = int(os.environ.get("LEAN_SILICON_JOBS", "8"))
        with ThreadPoolExecutor(max_workers=max_workers) as ex:
            built = list(ex.map(run_job, jobs))

        objs = [opath for _, opath in built]

        # Sanity-check: zero duplicate global definitions across runtime objects
        defined = {}
        dups = []
        for label, opath in built:
            nm_out = subprocess.check_output(["xcrun", "nm", "-g", "--defined-only", opath], text=True)
            for line in nm_out.splitlines():
                parts = line.split()
                if len(parts) >= 3 and parts[1] in ("T", "D", "S", "B", "C"):
                    sym = parts[2]
                    if sym in defined:
                        dups.append(f"{sym} ({defined[sym]} vs {label})")
                    else:
                        defined[sym] = label
        if dups:
            sys.exit("build_lean_rt_silicon.py: duplicate defined symbols:\n  " + "\n  ".join(dups))

        os.makedirs(os.path.dirname(out_a), exist_ok=True)
        tmp_a = out_a + ".tmp"
        subprocess.run(["libtool", "-static", "-o", tmp_a, *objs], check=True)
        os.replace(tmp_a, out_a)
        with open(stamp_path, "w") as sf:
            sf.write(stamp + "\n")
        print(
            f"build_lean_rt_silicon.py: built {out_a} ({os.path.getsize(out_a)} B, "
            f"{len(objs)} pure-Lean/Mini objects, {len(defined)} exported symbols, 0 duplicates)"
        )
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    main()
