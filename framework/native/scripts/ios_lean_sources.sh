#!/bin/bash
# Prepare a LeanNative native app for Xcode: build it with Lake, gather the C that Lean generated for the
# app and for the LeanNative framework, write the initializer the C shim calls, and retarget Lean's
# runtime and standard library (macOS static libraries) to the platform asked for.
#
#   ios_lean_sources.sh <app package dir> <root module> <out dir> [iossim|ios|maccatalyst]
#
# maccatalyst builds universal libraries (arm64 + x86_64). Lean installs only the host's architecture, so
# the other slice comes from LEAN_X86_64_PREFIX: Lean's official macOS x86_64 release of the same version,
# fetched by fetch_lean_x86_64.sh (only its lib/ archives are used; nothing from it runs).
#
# Out: <out>/lean-c/*.c (one per Lean module, flattened), <out>/lean-c/leannative_app_initialize.c,
#      <out>/native-shell/{LeanNativeShell.h,*.m} (the shell's Objective-C, printed by `lake exe leannative-shell`: build
#      output, never a source),
#      <out>/lib/{libLean,libStd,libInit,libleanrt,libuv,libgmp}.a
# The retargeting rewrites each object's LC_BUILD_VERSION (platform 7 = iOS simulator, 2 = iOS, 6 = Mac
# Catalyst; minos 17.0, the deployment target, which clang also writes for -target …-ios17.0-macabi); Lean
# does not support this. <out>/lib/.platform records the platform the libraries were made for: they are
# made again when it changes.
set -euo pipefail
APP="$(cd "$1" && pwd -P)"; ROOT="$2"; OUT="$3"; PLATFORM="${4:-iossim}"
HERE="$(cd "$(dirname "$0")" && pwd)"
case "$PLATFORM" in iossim) plat=7 ;; ios) plat=2 ;; maccatalyst) plat=6 ;; *) echo "platform: iossim, ios or maccatalyst" >&2; exit 2 ;; esac
FW_LEAN="$(cd "$HERE/../../lean" && pwd -P)"
TOOLCHAIN="$(cd "$APP" && dirname "$(dirname "$(elan which lean)")")"
mkdir -p "$OUT/lean-c" "$OUT/lib" "$OUT/native-shell"
OUT_ABS="$(cd "$OUT" && pwd)"
(cd "$APP" && lake build >/dev/null)
# the shell's Objective-C, printed from framework/lean/LeanNativeShell (its checks against the protocol run first)
(cd "$APP" && lake exe leannative-shell "$OUT_ABS/native-shell")
# Each file is written only when its text changes, and only files no module makes any more are removed: Xcode
# goes by modification times, so rewriting them all made it compile every one again whenever the sources were
# prepared a second time (a CI app job prepares them for the build and again for the UI tests).
KEEP="$(mktemp)"; trap 'rm -f "$KEEP" "$KEEP.dosyntax" "$KEEP.init" "$KEEP.closure"' EXIT
put() { cmp -s "$1" "$2" || cp "$1" "$2"; echo "$(basename "$2")" >> "$KEEP"; }
# the C of every module in the root's import closure (app and LeanNative only; Init/Std/Lean are the libraries)
# every package the app depends on by path or git (from its lake-manifest.json), plus LeanNative as a fallback
PKGS=$(/usr/bin/python3 -c '
import json, os, sys
app = sys.argv[1]
manifest = os.path.join(app, "lake-manifest.json")
if os.path.isfile(manifest):
    m = json.load(open(manifest))
    pkgs_dir = m.get("packagesDir") or ".lake/packages"
    for p in m.get("packages", []):
        name = p.get("name") or ""
        ptype = p.get("type", "path")
        d = None
        if ptype == "path":
            raw = p.get("dir") or p.get("path")
            if raw: d = os.path.realpath(os.path.join(app, raw))
        elif ptype == "git":
            raw = os.path.join(pkgs_dir, name, p.get("subDir") or "")
            d = os.path.realpath(os.path.join(app, raw))
        if d: print(f"{name}\t{d}")
' "$APP")
PKG_DIRS=()
LEANCOV_DIR=""
while IFS=$'\t' read -r pname pdir; do
  [ -n "$pdir" ] || continue
  PKG_DIRS+=("$pdir")
  if [ "$pname" = "leancov" ] && [ -z "$LEANCOV_DIR" ]; then
    LEANCOV_DIR="$pdir"
  fi
done <<< "$PKGS"
PKG_DIRS+=("$FW_LEAN")
/usr/bin/python3 "$HERE/import_closure.py" "$ROOT" "$APP" "${PKG_DIRS[@]}" > "$KEEP.closure"
pkg=$(grep -m1 '^name' "$APP/lakefile.toml" | sed 's/.*= *"\(.*\)"/\1/')
root_init_sym="initialize_${pkg}_$(echo "$ROOT" | tr '.' '_')"
HAS_CRYPTOKIT=0
CRYPTOKIT_DIR=""
while IFS=$'\t' read -r pname pdir; do
  if [ "$pname" = "cryptokit" ] && [ -n "$pdir" ]; then
    HAS_CRYPTOKIT=1
    CRYPTOKIT_DIR="$pdir"
  fi
done <<< "$PKGS"
if [ -n "${LEAN_SILICON:-}" ]; then
  mkdir -p "$OUT/lean-c-audit" "$OUT/lean-o" "$OUT/lean-o-x86_64"
  rm -f "$OUT/lean-c-audit/"*.c "$OUT/lean-o/"*.o "$OUT/lean-o-x86_64/"*.o "$OUT/lib/libLeanAppSilicon.a" "$OUT/lib/libLeanAppSilicon_arm64.a" "$OUT/lib/libLeanAppSilicon_x86_64.a" "$OUT/lib/LNMenuBar" "$OUT/lib/libLNMenuBarSilicon.a"
  (cd "$APP" && lake build LeanNativeObjC.Bindings LeanNativeObjC.FFI LeanNativeObjC.LNApp >/dev/null)
  /usr/bin/python3 - "$APP" "$OUT" "$PLATFORM" "$LEAN_SILICON" "${LEAN_SILICON_STRICT:-0}" "$LEANCOV_DIR" "$KEEP.closure" "$KEEP" "$root_init_sym" "$HAS_CRYPTOKIT" "$(cd "$HERE/.." && pwd)" "$CRYPTOKIT_DIR" "${LEAN_X86_64_PREFIX:-}" "$FW_LEAN" <<'PY'
import os, shutil, subprocess, sys
from concurrent.futures import ThreadPoolExecutor

app, out_dir, platform, silicon, strict, leancov_dir, closure_path, keep_path, root_init_sym, has_cryptokit, native_dir, cryptokit_dir, x86_prefix, fw_lean = sys.argv[1:15]
strict = (strict == "1")
has_cryptokit = (has_cryptokit == "1")
rows = [l.strip().split("\t") for l in open(closure_path) if l.strip()]

env_txt = subprocess.check_output(["lake", "env", "env"], cwd=app, text=True)
env = {}
for line in env_txt.splitlines():
    if "=" in line:
        k, v = line.split("=", 1)
        env[k] = v

work = []
keep_names = []
for pkgdir, mod in rows:
    rel = mod.replace(".", "/")
    cfile = os.path.join(pkgdir, ".lake/build/ir", rel + ".c")
    if not os.path.isfile(cfile):
        sys.exit(f"missing C for {mod} ({cfile})")
    txt = open(cfile, "r", errors="replace").read()
    if "\nint main(" in txt or txt.startswith("int main("):
        continue
    base = mod.replace(".", "_")
    # Always mirror C for ios-project capability string audit
    shutil.copyfile(cfile, os.path.join(out_dir, "lean-c-audit", base + ".c"))
    if mod == "LeanCov.DoSyntax" and leancov_dir and pkgdir == leancov_dir:
        continue
    work.append((pkgdir, mod, rel, base, cfile))

def build_one(item):
    pkgdir, mod, rel, base, cfile = item
    src = os.path.join(pkgdir, rel + ".lean")
    setup = os.path.join(pkgdir, ".lake/build/ir", rel + ".setup.json")
    obj = os.path.join(out_dir, "lean-o", base + ".o")
    r = subprocess.run(
        [silicon, "--arch", "arm64", "--format", "macho64", "--platform", platform, "--minos", "17.0",
         "--no-main", "--quiet", "--setup", setup, "compile-file", src, obj],
        cwd=app, env=env, capture_output=True, text=True
    )
    if r.returncode == 0:
        return (mod, True, obj, cfile, base, "")
    err = " | ".join((r.stdout + "\n" + r.stderr).strip().splitlines()[-3:])
    return (mod, False, obj, cfile, base, err)

with ThreadPoolExecutor(max_workers=int(os.environ.get("LEAN_SILICON_JOBS", "8"))) as ex:
    results = list(ex.map(build_one, work))

ok_objs = []
fallbacks = 0
for mod, ok, obj, cfile, base, err in results:
    if ok:
        ok_objs.append(obj)
    else:
        if strict:
            sys.exit(f"ios_lean_sources.sh: LEAN_SILICON_STRICT=1 failed on {mod}: {err}")
        sys.stderr.write(f"ios_lean_sources.sh: lean-silicon fallback to clang for {mod}: {err}\n")
        dst = os.path.join(out_dir, "lean-c", base + ".c")
        shutil.copyfile(cfile, dst)
        keep_names.append(base + ".c")
        fallbacks += 1

# Compile pure-Lean 4 native ARM64 Mach-O adapters directly via `lean-silicon compile-file`
# (ImpureBridge + declarative __ls_* ObjC/HFA/Block metadata), replacing:
#   - leannative_app_initialize.c (5 LOC)
#   - framework/native/c/leannative.c (92 LOC)
#   - LNNode.m + LNEvent* (96 LOC)
#   - LNStore.m (130 LOC)
#   - LNApp.m (143 LOC)
#   - libs/cryptokit/native/cryptokit_lean.c (165 LOC, when present; keeps CryptoKitBridge.swift)
init_lean = os.path.join(out_dir, "lean-o", "leannative_app_initialize.lean")
open(init_lean, "w").write(
    f'@[extern "{root_init_sym}"]\n'
    f'opaque appRootInit (builtin : UInt8) : BaseIO UInt64\n\n'
    f'@[export leannative_app_initialize]\n'
    f'def leannativeAppInit : BaseIO UInt64 := appRootInit 1\n'
)

objc_dir = os.path.join(fw_lean, "LeanNativeObjC")
ln_app_mod = "LeanNativeObjC.LNAppCatalyst" if platform == "maccatalyst" else "LeanNativeObjC.LNAppIOS"
ln_app_lean = os.path.join(objc_dir, "LNAppCatalyst.lean" if platform == "maccatalyst" else "LNAppIOS.lean")

adapter_jobs = [
    ("leannative_app_initialize", init_lean, os.path.join(out_dir, "lean-o", "leannative_app_initialize.o")),
    ("LeanNativeObjC.LeanNativeBridge", os.path.join(objc_dir, "LeanNativeBridge.lean"), os.path.join(out_dir, "lean-o", "leannative_bridge.o")),
    ("LeanNativeObjC.LNNode", os.path.join(objc_dir, "LNNode.lean"), os.path.join(out_dir, "lean-o", "leannative_lnnode.o")),
    ("LeanNativeObjC.LNStore", os.path.join(objc_dir, "LNStore.lean"), os.path.join(out_dir, "lean-o", "leannative_lnstore.o")),
    (ln_app_mod, ln_app_lean, os.path.join(out_dir, "lean-o", "leannative_lnapp.o")),
]
if has_cryptokit and cryptokit_dir:
    ck_lean = os.path.join(cryptokit_dir, "native", "CryptoKitLeanBridge.lean")
    if not os.path.isfile(ck_lean):
        sys.exit(f"ios_lean_sources.sh: missing {ck_lean}")
    adapter_jobs.append(("CryptoKitLeanBridge", ck_lean, os.path.join(out_dir, "lean-o", "cryptokit_lean.o")))

def build_adapter(item):
    mod_name, src, obj = item
    r = subprocess.run(
        [silicon, "--arch", "arm64", "--format", "macho64", "--platform", platform, "--minos", "17.0",
         "--no-init", "--no-main", "--no-boxed", "--quiet", "--mod-name", mod_name,
         "compile-file", src, obj],
        cwd=app, env=env, capture_output=True, text=True
    )
    if r.returncode != 0:
        raise RuntimeError(f"native adapter compile failed for {mod_name}: {(r.stdout + chr(10) + r.stderr).strip()}")
    return obj

with ThreadPoolExecutor(max_workers=int(os.environ.get("LEAN_SILICON_JOBS", "8"))) as ex:
    adapter_objs = list(ex.map(build_adapter, adapter_jobs))
ok_objs.extend(adapter_objs)

# Trim ObjC files superseded by the native ARM64 ObjC / HFA / Block emitters (build output only).
# For universal Mac Catalyst builds, first compile the legacy x86_64 slice with Clang
# so Apple Silicon runs 100% lean-silicon while Intel Macs keep full compatibility.
ln_node = os.path.join(out_dir, "native-shell", "LNNode.m")
ln_app = os.path.join(out_dir, "native-shell", "LNApp.m")
ln_store = os.path.join(out_dir, "native-shell", "LNStore.m")
ln_menubar_src = os.path.join(native_dir, "mac", "LNMenuBar.m")
ln_menubar_lean = os.path.join(objc_dir, "LNMenuBar.lean")

x86_objs = []
menubar_built = False
if platform == "maccatalyst" and os.path.isfile(ln_menubar_lean):
    # Compile pure-Lean 4 LNMenuBar.lean (replaces LNMenuBar.m 109 LOC -> 0) via ImpureBridge
    # and link directly via Apple ld64 (-bundle) with ZERO .m files, ZERO libleanrt, and ZERO Clang on arm64!
    sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True).strip()
    sdk_ver = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-version"], text=True).strip()
    mb_arm_obj = os.path.join(out_dir, "lean-o", "LNMenuBar_arm64.o")
    mb_arm_bin = os.path.join(out_dir, "lean-o", "LNMenuBar_arm64")
    mb_final = os.path.join(out_dir, "lib", "LNMenuBar")
    subprocess.run(
        [silicon, "--arch", "arm64", "--format", "macho64", "--platform", "macos", "--minos", "14.0",
         "--no-init", "--no-main", "--no-boxed", "--quiet", "--mod-name", "LeanNativeObjC.LNMenuBar",
         "compile-file", ln_menubar_lean, mb_arm_obj],
        cwd=app, env=env, check=True
    )
    subprocess.run(
        ["xcrun", "ld", "-bundle", "-arch", "arm64", "-platform_version", "macos", "14.0", sdk_ver,
         "-syslibroot", sdk, "-o", mb_arm_bin, mb_arm_obj,
         "-framework", "AppKit", "-framework", "Foundation", "-lobjc", "-lSystem"],
        check=True
    )
    if x86_prefix and os.path.isdir(x86_prefix):
        xc_clang = subprocess.check_output(["xcrun", "-f", "clang"], text=True).strip()
        mb_x86_obj = os.path.join(out_dir, "lean-o-x86_64", "LNMenuBar_x86_64.o")
        mb_x86_bin = os.path.join(out_dir, "lean-o-x86_64", "LNMenuBar_x86_64")
        subprocess.run(
            [xc_clang, "-target", "x86_64-apple-macos14.0", "-isysroot", sdk,
             "-fobjc-arc", "-fmodules", "-O2", "-DNDEBUG", "-c", ln_menubar_src, "-o", mb_x86_obj],
            check=True
        )
        subprocess.run(
            ["xcrun", "ld", "-bundle", "-arch", "x86_64", "-platform_version", "macos", "14.0", sdk_ver,
             "-syslibroot", sdk, "-o", mb_x86_bin, mb_x86_obj,
             "-framework", "AppKit", "-framework", "Foundation", "-lobjc", "-lSystem"],
            check=True
        )
        subprocess.run(["lipo", "-create", mb_arm_bin, mb_x86_bin, "-output", mb_final], check=True)
        os.remove(mb_arm_bin)
        os.remove(mb_x86_bin)
    else:
        os.replace(mb_arm_bin, mb_final)
    os.chmod(mb_final, 0o755)
    menubar_built = True

if platform == "maccatalyst" and x86_prefix and os.path.isdir(x86_prefix):
    x86_dir = os.path.join(out_dir, "lean-o-x86_64")
    xc_clang = subprocess.check_output(["xcrun", "-f", "clang"], text=True).strip()
    sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True).strip()
    ios_sup_inc = os.path.join(sdk, "System/iOSSupport/usr/include")
    ios_sup_fw = os.path.join(sdk, "System/iOSSupport/System/Library/Frameworks")
    base_cc = [
        xc_clang, "-target", "x86_64-apple-ios17.0-macabi", "-isysroot", sdk,
        "-isystem", ios_sup_inc, "-iframework", ios_sup_fw,
        "-O2", "-DNDEBUG", "-w", f"-I{x86_prefix}/include",
    ]
    x86_jobs = []
    # 1. All Lean modules (legacy C -> x86_64 .o)
    for _, _, _, base, cfile in work:
        x86_jobs.append((base_cc + ["-c", cfile, "-o", os.path.join(x86_dir, base + ".o")], os.path.join(x86_dir, base + ".o")))
    # 2. App init shim
    init_c = os.path.join(x86_dir, "leannative_app_initialize.c")
    open(init_c, "w").write(
        f"#include <lean/lean.h>\nlean_object *{root_init_sym}(uint8_t builtin);\n"
        f"lean_object *leannative_app_initialize(void) {{ return {root_init_sym}(1); }}\n"
    )
    x86_jobs.append((base_cc + ["-c", init_c, "-o", os.path.join(x86_dir, "leannative_app_initialize.o")], os.path.join(x86_dir, "leannative_app_initialize.o")))
    # 3. leannative.c
    ln_c = os.path.join(native_dir, "c", "leannative.c")
    if os.path.isfile(ln_c):
        x86_jobs.append((base_cc + [f"-I{os.path.join(native_dir, 'c')}", "-c", ln_c, "-o", os.path.join(x86_dir, "leannative.o")], os.path.join(x86_dir, "leannative.o")))
    # 4. cryptokit_lean.c
    if has_cryptokit and cryptokit_dir:
        ck_c = os.path.join(cryptokit_dir, "native", "cryptokit_lean.c")
        if os.path.isfile(ck_c):
            x86_jobs.append((base_cc + [f"-I{os.path.join(cryptokit_dir, 'native')}", "-c", ck_c, "-o", os.path.join(x86_dir, "cryptokit_lean.o")], os.path.join(x86_dir, "cryptokit_lean.o")))
    # 5. LNNode.m + LNApp.m + LNStore.m (full legacy x86_64 slice; LNStore.m includes LNEvent*)
    shell_inc = os.path.join(out_dir, "native-shell")
    objc_flags = ["-fobjc-arc", "-fmodules", f"-I{shell_inc}", f"-I{os.path.join(native_dir, 'c')}"]
    for mpath, oname in [(ln_node, "LNNode.o"), (ln_app, "LNApp.o"), (ln_store, "LNStore.o")]:
        if os.path.isfile(mpath):
            x86_jobs.append((base_cc + objc_flags + ["-c", mpath, "-o", os.path.join(x86_dir, oname)], os.path.join(x86_dir, oname)))

    def compile_x86(item):
        cmd, obj = item
        r = subprocess.run(cmd, capture_output=True, text=True)
        if r.returncode != 0:
            raise RuntimeError(f"x86_64 legacy compile failed for {obj}: {r.stderr[-400:]}")
        return obj

    with ThreadPoolExecutor(max_workers=int(os.environ.get("LEAN_SILICON_JOBS", "8"))) as ex:
        x86_objs = list(ex.map(compile_x86, x86_jobs))

for superseded_m in (ln_node, ln_app, ln_store):
    if os.path.isfile(superseded_m):
        os.remove(superseded_m)

if ok_objs:
    arm_a = os.path.join(out_dir, "lib", "libLeanAppSilicon_arm64.a")
    final_a = os.path.join(out_dir, "lib", "libLeanAppSilicon.a")
    if x86_objs:
        x86_a = os.path.join(out_dir, "lib", "libLeanAppSilicon_x86_64.a")
        subprocess.run(["libtool", "-static", "-o", arm_a, *ok_objs], check=True)
        subprocess.run(["libtool", "-static", "-o", x86_a, *x86_objs], check=True)
        subprocess.run(["lipo", "-create", arm_a, x86_a, "-output", final_a], check=True)
        os.remove(arm_a)
        os.remove(x86_a)
    else:
        subprocess.run(["libtool", "-static", "-o", final_a, *ok_objs], check=True)

with open(keep_path, "a") as kf:
    for n in keep_names:
        kf.write(n + "\n")

extra = f" + {len(adapter_objs)} pure-Lean native adapters (init/bridge/LNNode/LNStore/LNApp" + ("/CryptoKit" if has_cryptokit else "") + ")" + (" + pure-Lean LNMenuBar.bundle" if menubar_built else "")
if x86_objs:
    extra += f" + universal x86_64 legacy slice ({len(x86_objs)} objs)"
print(f"ios_lean_sources.sh: lean-silicon ARM64 Mach-O ({platform}): {len(ok_objs)-len(adapter_objs)}/{len(work)} modules (clang fallback: {fallbacks}){extra}")
PY
  if [ -z "$LEANCOV_DIR" ]; then
    # LEAN_SILICON_RT=0 keeps Lean's own runtime (libleanrt, libuv, libgmp) under the lean-silicon app and
    # stdlib: the pure-Lean runtime has no libuv, so an app that uses Std's sockets, DNS or timers needs it
    if [ "${LEAN_SILICON_RT:-1}" = 1 ]; then
      /usr/bin/python3 "$HERE/build_lean_rt_silicon.py" \
        "$APP" "$FW_LEAN" "$OUT/lib/libLeanRtSilicon.a" \
        "$PLATFORM" "$LEAN_SILICON" "$TOOLCHAIN" "${LEAN_SILICON_STRICT:-0}"
    else
      rm -f "$OUT/lib/libLeanRtSilicon.a" "$OUT/lib/.rt-silicon.stamp"
    fi
    STD_INPUTS=("$OUT/lib/libLeanAppSilicon.a")
    [ -f "$OUT/lib/libLeanRtSilicon.a" ] && STD_INPUTS+=("$OUT/lib/libLeanRtSilicon.a")
    STD_STRICT=()
    [ "${LEAN_SILICON_STRICT:-0}" = 1 ] && STD_STRICT=(--strict)
    /usr/bin/python3 "$HERE/build_lean_stdlib_silicon.py" \
      --target "$PLATFORM" --app-dir "$APP" --inputs "${STD_INPUTS[@]}" \
      --out "$OUT/lib/libLeanStdSilicon.a" --lean-silicon "$LEAN_SILICON" \
      --toolchain "$TOOLCHAIN" ${STD_STRICT[@]+"${STD_STRICT[@]}"}
  else
    rm -f "$OUT/lib/libLeanStdSilicon.a" "$OUT/lib/.stdlib-silicon.stamp" \
          "$OUT/lib/libLeanRtSilicon.a" "$OUT/lib/.rt-silicon.stamp"
  fi
  if [ -n "$LEANCOV_DIR" ]; then
    cat > "$KEEP.dosyntax" <<'C'
// Generated by ios_lean_sources.sh: runtime-only initializer for LeanCov.DoSyntax.
#include <lean/lean.h>
lean_object *runtime_initialize_leancov_LeanCov_Runtime(uint8_t builtin);
lean_object *initialize_leancov_LeanCov_Runtime(uint8_t builtin);
LEAN_EXPORT lean_object *runtime_initialize_leancov_LeanCov_DoSyntax(uint8_t builtin) {
    return runtime_initialize_leancov_LeanCov_Runtime(builtin);
}
LEAN_EXPORT lean_object *initialize_leancov_LeanCov_DoSyntax(uint8_t builtin) {
    return initialize_leancov_LeanCov_Runtime(builtin);
}
C
    put "$KEEP.dosyntax" "$OUT/lean-c/LeanCov_DoSyntax.c"; rm -f "$KEEP.dosyntax"
  fi
else
  rm -rf "$OUT/lean-c-audit" "$OUT/lean-o" "$OUT/lib/libLeanAppSilicon.a" "$OUT/lib/libLeanStdSilicon.a" "$OUT/lib/libLeanRtSilicon.a" "$OUT/lib/LNMenuBar" "$OUT/lib/.stdlib-silicon.stamp" "$OUT/lib/.rt-silicon.stamp"
  while IFS=$'\t' read -r pkgdir mod; do
    f="$pkgdir/.lake/build/ir/$(echo "$mod" | tr '.' '/').c"
    [ -f "$f" ] || { echo "missing C for $mod ($f)" >&2; exit 1; }
    grep -q '^int main(' "$f" && continue
    if [ "$mod" = "LeanCov.DoSyntax" ] && [ -n "$LEANCOV_DIR" ] && [ "$pkgdir" = "$LEANCOV_DIR" ]; then
      # LeanCov.DoSyntax is compile-time elaborator syntax (`public meta import Lean.Elab.Do`); its
      # full initializer pulls in Lean's compiler C++ symbols that do not exist in iOS static archives.
      # At runtime instrumented modules only need LeanCov.Runtime initialized.
      cat > "$KEEP.dosyntax" <<'C'
// Generated by ios_lean_sources.sh: runtime-only initializer for LeanCov.DoSyntax.
#include <lean/lean.h>
lean_object *runtime_initialize_leancov_LeanCov_Runtime(uint8_t builtin);
lean_object *initialize_leancov_LeanCov_Runtime(uint8_t builtin);
LEAN_EXPORT lean_object *runtime_initialize_leancov_LeanCov_DoSyntax(uint8_t builtin) {
    return runtime_initialize_leancov_LeanCov_Runtime(builtin);
}
LEAN_EXPORT lean_object *initialize_leancov_LeanCov_DoSyntax(uint8_t builtin) {
    return initialize_leancov_LeanCov_Runtime(builtin);
}
C
      put "$KEEP.dosyntax" "$OUT/lean-c/LeanCov_DoSyntax.c"; rm -f "$KEEP.dosyntax"
      continue
    fi
    put "$f" "$OUT/lean-c/$(echo "$mod" | tr '.' '_').c"
  done < "$KEEP.closure"
fi
# When the app depends on leancov (path or git dep in lake-manifest.json), include its C coverage runtime so
# Xcode compiles it natively into the app binary.
if [ -n "$LEANCOV_DIR" ]; then
  rt="$LEANCOV_DIR/c/leancov_rt.c"
  [ -f "$rt" ] || { echo "missing leancov runtime ($rt)" >&2; exit 1; }
  put "$rt" "$OUT/lean-c/leancov_rt.c"
fi
if [ -z "${LEAN_SILICON:-}" ]; then
  sym="$root_init_sym"
  cat > "$KEEP.init" <<C
// Generated by ios_lean_sources.sh: the app's root module initializer, called by leannative_boot().
#include <lean/lean.h>
lean_object *$sym(uint8_t builtin);
lean_object *leannative_app_initialize(void) { return $sym(1); }
C
  put "$KEEP.init" "$OUT/lean-c/leannative_app_initialize.c"; rm -f "$KEEP.init"
fi
for c in "$OUT/lean-c/"*.c; do [ -e "$c" ] || continue; grep -qxF "$(basename "$c")" "$KEEP" || rm -f "$c"; done
USE_STDLIB_SILICON=0
[ -f "$OUT/lib/libLeanStdSilicon.a" ] && USE_STDLIB_SILICON=1
USE_RT_SILICON=0
[ -f "$OUT/lib/libLeanRtSilicon.a" ] && USE_RT_SILICON=1
X86="${LEAN_X86_64_PREFIX:-}"
HAVE_X86=0
if [ "$PLATFORM" = maccatalyst ] && [ -n "$X86" ]; then
  # the same Lean as the toolchain: version.h may differ only in the platform it was built for
  diff <(grep -v LEAN_PLATFORM_TARGET "$TOOLCHAIN/include/lean/version.h") <(grep -v LEAN_PLATFORM_TARGET "$X86/include/lean/version.h") >/dev/null \
    || { echo "LEAN_X86_64_PREFIX ($X86) is not the toolchain's Lean version ($TOOLCHAIN)" >&2; exit 1; }
  HAVE_X86=1
fi
if [ "$USE_STDLIB_SILICON" = 1 ] && [ "$USE_RT_SILICON" = 1 ]; then
  LIBS=""
  if [ "$HAVE_X86" = 1 ]; then
    X86_ONLY_LIBS="lean/libLean.a lean/libStd.a lean/libInit.a lean/libleanrt.a libuv.a libgmp.a"
    [ -f "$X86/lib/lean/libcadical.a" ] && X86_ONLY_LIBS="$X86_ONLY_LIBS lean/libcadical.a"
    [ -f "$X86/lib/libcrypto.a" ] && X86_ONLY_LIBS="$X86_ONLY_LIBS libcrypto.a"
  else
    X86_ONLY_LIBS=""
  fi
elif [ "$USE_STDLIB_SILICON" = 1 ]; then
  LIBS="lean/libleanrt.a libuv.a libgmp.a"
  for opt in lean/libcadical.a libcrypto.a; do
    if [ -f "$TOOLCHAIN/lib/$opt" ] && { [ "$HAVE_X86" = 0 ] || [ -f "$X86/lib/$opt" ]; }; then
      LIBS="$LIBS $opt"
    fi
  done
  if [ "$HAVE_X86" = 1 ]; then
    X86_ONLY_LIBS="lean/libLean.a lean/libStd.a lean/libInit.a"
  else
    X86_ONLY_LIBS=""
  fi
else
  LIBS="lean/libLean.a lean/libStd.a lean/libInit.a lean/libleanrt.a libuv.a libgmp.a"
  for opt in lean/libcadical.a libcrypto.a; do
    if [ -f "$TOOLCHAIN/lib/$opt" ] && { [ "$HAVE_X86" = 0 ] || [ -f "$X86/lib/$opt" ]; }; then
      LIBS="$LIBS $opt"
    fi
  done
  X86_ONLY_LIBS=""
fi
# Instrumented Lean modules import LeanCov.DoSyntax (which has a meta import of Lean.Elab.Do); Lean's
# cross-module specializer can reuse helper symbols from libLean.a whose object files reference libleancpp.a.
if [ -n "$LEANCOV_DIR" ] && [ -f "$TOOLCHAIN/lib/lean/libleancpp.a" ]; then
  if [ "$HAVE_X86" = 0 ] || [ -f "$X86/lib/lean/libleancpp.a" ]; then
    LIBS="$LIBS lean/libleancpp.a"
  fi
else
  rm -f "$OUT/lib/libleancpp.a"
fi
# libraries made for another platform, toolchain or retargeter are made again
STAMP="$PLATFORM|$TOOLCHAIN|${X86:-}|std=${USE_STDLIB_SILICON}|rt=${USE_RT_SILICON}|$(/usr/bin/shasum -a 256 "$HERE/retarget_ar.py" | /usr/bin/awk '{print $1}')"
if [ "$(cat "$OUT/lib/.platform" 2>/dev/null)" != "$STAMP" ]; then
  for old_a in "$OUT/lib/"*.a; do
    [ -e "$old_a" ] || continue
    case "$(basename "$old_a")" in
      libLeanAppSilicon.a|libLeanStdSilicon.a|libLeanRtSilicon.a|libLNMenuBarSilicon.a) continue ;;
    esac
    rm -f "$old_a"
  done
fi
if [ "$USE_STDLIB_SILICON" = 1 ] && [ "$HAVE_X86" = 0 ]; then
  rm -f "$OUT/lib/libLean.a" "$OUT/lib/libStd.a" "$OUT/lib/libInit.a"
fi
if [ "$USE_RT_SILICON" = 1 ] && [ "$HAVE_X86" = 0 ]; then
  rm -f "$OUT/lib/libleanrt.a" "$OUT/lib/libcadical.a" "$OUT/lib/libuv.a" "$OUT/lib/libgmp.a" "$OUT/lib/libcrypto.a"
fi
for l in $LIBS; do
  out="$OUT/lib/$(basename "$l")"
  [ "$out" -nt "$TOOLCHAIN/lib/$l" ] && continue
  if [ "$HAVE_X86" = 1 ]; then
    /usr/bin/python3 "$HERE/retarget_ar.py" "$plat" 17.0 "$TOOLCHAIN/lib/$l" "$out.arm64" >/dev/null
    /usr/bin/python3 "$HERE/retarget_ar.py" "$plat" 17.0 "$X86/lib/$l" "$out.x86_64" >/dev/null
    lipo -create "$out.arm64" "$out.x86_64" -output "$out"
    rm -f "$out.arm64" "$out.x86_64"
  else
    /usr/bin/python3 "$HERE/retarget_ar.py" "$plat" 17.0 "$TOOLCHAIN/lib/$l" "$out" >/dev/null
  fi
done
if [ "$HAVE_X86" = 1 ] && [ -n "$X86_ONLY_LIBS" ]; then
  for l in $X86_ONLY_LIBS; do
    out="$OUT/lib/$(basename "$l")"
    [ "$out" -nt "$X86/lib/$l" ] && continue
    /usr/bin/python3 "$HERE/retarget_ar.py" "$plat" 17.0 "$X86/lib/$l" "$out" >/dev/null
  done
fi
echo "$STAMP" > "$OUT/lib/.platform"
echo "$OUT/lean-c: $(ls "$OUT/lean-c" | wc -l | tr -d ' ') C files; $OUT/native-shell: $(ls "$OUT/native-shell" | wc -l | tr -d ' ') shell files; $OUT/lib: retargeted to $PLATFORM; toolchain $TOOLCHAIN"
