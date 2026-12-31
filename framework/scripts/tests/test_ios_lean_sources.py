"""Tests for framework/native/scripts/ios_lean_sources.sh: LeanCov runtime inclusion,
LeanCov.DoSyntax runtime stubbing, symlinked package resolution, mtime stability, and clean
removal when leancov is absent.
"""
import json
import os
import shutil
import subprocess
import tempfile
import time
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "native" / "scripts" / "ios_lean_sources.sh"
BUILD_IOS = ROOT / "native" / "ci" / "build-ios"
UI_TESTS = ROOT / "native" / "ci" / "ui-tests"


class IosLeanSourcesTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tools = Path(tempfile.mkdtemp())
        # Build a minimal valid arm64 Mach-O static archive once so retarget_ar.py runs for real.
        src = cls.tools / "stub.c"
        obj = cls.tools / "stub.o"
        src.write_text("int ln_stub_symbol(void) { return 0; }\n")
        subprocess.run(["xcrun", "clang", "-arch", "arm64", "-c", str(src), "-o", str(obj)], check=True)
        cls.archive = cls.tools / "stub.a"
        subprocess.run(["ar", "rcs", str(cls.archive), str(obj)], check=True)

        # Fake Lean toolchain with the archives ios_lean_sources.sh retargets.
        cls.toolchain = cls.tools / "toolchain"
        (cls.toolchain / "bin").mkdir(parents=True)
        (cls.toolchain / "bin" / "lean").write_text("#!/bin/sh\nexit 0\n")
        (cls.toolchain / "bin" / "lean").chmod(0o755)
        for rel in [
            "lib/lean/libLean.a",
            "lib/lean/libStd.a",
            "lib/lean/libInit.a",
            "lib/lean/libleanrt.a",
            "lib/lean/libleancpp.a",
            "lib/libuv.a",
            "lib/libgmp.a",
        ]:
            dst = cls.toolchain / rel
            dst.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy(cls.archive, dst)

        # Fake PATH bin directory with elan and lake stubs.
        cls.fake_bin = cls.tools / "bin"
        cls.fake_bin.mkdir()
        elan = cls.fake_bin / "elan"
        elan.write_text(f"#!/bin/sh\nif [ \"$1\" = which ] && [ \"$2\" = lean ]; then\n  echo \"{cls.toolchain / 'bin' / 'lean'}\"\n  exit 0\nfi\nexit 1\n")
        elan.chmod(0o755)
        lake = cls.fake_bin / "lake"
        lake.write_text(
            "#!/bin/sh\n"
            "if [ \"$1\" = build ]; then exit 0; fi\n"
            "if [ \"$1\" = exe ] && [ \"$2\" = leannative-shell ]; then\n"
            "  mkdir -p \"$3\"\n"
            "  printf '// stub shell\\n' > \"$3/LNApp.m\"\n"
            "  exit 0\n"
            "fi\n"
            "exit 1\n"
        )
        lake.chmod(0o755)

    @classmethod
    def tearDownClass(cls):
        shutil.rmtree(cls.tools)

    def setUp(self):
        self.work = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.work)

    def make_pkg_module(self, pkg_dir: Path, mod: str, lean_src: str, c_src: str):
        parts = mod.split(".")
        lean_file = pkg_dir.joinpath(*parts[:-1], parts[-1] + ".lean")
        lean_file.parent.mkdir(parents=True, exist_ok=True)
        lean_file.write_text(lean_src)
        c_file = pkg_dir / ".lake" / "build" / "ir"
        c_file = c_file.joinpath(*parts[:-1], parts[-1] + ".c")
        c_file.parent.mkdir(parents=True, exist_ok=True)
        c_file.write_text(c_src)

    def make_leancov_pkg(self, pkg_dir: Path, include_rt: bool = True):
        self.make_pkg_module(
            pkg_dir,
            "LeanCov.DoSyntax",
            "module\npublic import LeanCov.Runtime\npublic meta import Lean.Elab.Do\n",
            "/* full compiler C that references initialize_Lean_Elab_Do */\n",
        )
        self.make_pkg_module(
            pkg_dir,
            "LeanCov.Runtime",
            "module\n",
            "/* LeanCov.Runtime C */\n",
        )
        if include_rt:
            rt = pkg_dir / "c" / "leancov_rt.c"
            rt.parent.mkdir(parents=True, exist_ok=True)
            rt.write_text("/* leancov runtime C */\nint leancov_rt_marker(void) { return 1; }\n")

    def make_leannative_pkg(self, pkg_dir: Path):
        self.make_pkg_module(
            pkg_dir,
            "LeanNative.Native",
            "-- fake LeanNative.Native\n",
            "/* LeanNative.Native from manifest pkg */\n",
        )

    def run_script(self, app_dir: Path, root_mod: str, out_dir: Path):
        env = os.environ.copy()
        env["PATH"] = f"{self.fake_bin}:{env.get('PATH', '')}"
        return subprocess.run(
            [str(SCRIPT), str(app_dir), root_mod, str(out_dir), "iossim"],
            env=env,
            capture_output=True,
            text=True,
        )

    def test_includes_leancov_rt_and_stubs_dosyntax_for_path_dep(self):
        app = self.work / "app"
        leancov = self.work / "leancov"
        ln_pkg = self.work / "leannative-pkg"
        out = self.work / "out"

        self.make_leancov_pkg(leancov)
        self.make_leannative_pkg(ln_pkg)
        (app / "lakefile.toml").parent.mkdir(parents=True, exist_ok=True)
        (app / "lakefile.toml").write_text('name = "demo"\n')
        (app / "lake-manifest.json").write_text(json.dumps({
            "version": "1.3.0",
            "packagesDir": ".lake/packages",
            "packages": [
                {"type": "path", "name": "leannative", "dir": str(ln_pkg)},
                {"type": "path", "name": "leancov", "dir": str(leancov)},
            ],
        }))
        self.make_pkg_module(
            app,
            "Demo",
            "import LeanNative.Native\nimport LeanCov.DoSyntax\n",
            "/* Demo C */\n",
        )

        res = self.run_script(app, "Demo", out)
        self.assertEqual(res.returncode, 0, res.stderr)
        rt_out = out / "lean-c" / "leancov_rt.c"
        self.assertTrue(rt_out.is_file())
        self.assertIn("leancov_rt_marker", rt_out.read_text())
        self.assertTrue((out / "lean-c" / "LeanCov_Runtime.c").is_file())
        dosyntax = (out / "lean-c" / "LeanCov_DoSyntax.c").read_text()
        self.assertIn("initialize_leancov_LeanCov_DoSyntax", dosyntax)
        self.assertIn("initialize_leancov_LeanCov_Runtime", dosyntax)
        self.assertNotIn("initialize_Lean_Elab_Do", dosyntax)
        self.assertIn("manifest pkg", (out / "lean-c" / "LeanNative_Native.c").read_text())
        self.assertTrue((out / "lib" / "libleancpp.a").is_file())

        # Re-running with identical sources preserves leancov_rt.c mtime (put() stability).
        old_mtime = rt_out.stat().st_mtime_ns
        time.sleep(0.02)
        res2 = self.run_script(app, "Demo", out)
        self.assertEqual(res2.returncode, 0, res2.stderr)
        self.assertEqual(rt_out.stat().st_mtime_ns, old_mtime)

    def test_includes_leancov_rt_for_git_dep_and_resolves_symlinked_packages(self):
        orig_packages = self.work / "orig-packages"
        ln_repo = orig_packages / "leannative"
        ln_lean = ln_repo / "framework" / "lean"
        self.make_leannative_pkg(ln_lean)

        leancov_repo = orig_packages / "leancov"
        self.make_leancov_pkg(leancov_repo)

        app = self.work / "staged-app"
        pkgs_dir = app / ".lake" / "packages"
        pkgs_dir.mkdir(parents=True)
        os.symlink(ln_repo, pkgs_dir / "leannative")
        os.symlink(leancov_repo, pkgs_dir / "leancov")

        (app / "lakefile.toml").write_text('name = "staged"\n')
        (app / "lake-manifest.json").write_text(json.dumps({
            "version": "1.3.0",
            "packagesDir": ".lake/packages",
            "packages": [
                {"type": "git", "name": "leannative", "subDir": "framework/lean"},
                {"type": "git", "name": "leancov", "subDir": None},
            ],
        }))
        self.make_pkg_module(
            app,
            "Staged",
            "import LeanNative.Native\nimport LeanCov.DoSyntax\n",
            "/* Staged C */\n",
        )
        out = self.work / "out"

        res = self.run_script(app, "Staged", out)
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertTrue((out / "lean-c" / "leancov_rt.c").is_file())
        self.assertTrue((out / "lean-c" / "LeanCov_Runtime.c").is_file())
        self.assertTrue((out / "lean-c" / "LeanNative_Native.c").is_file())
        self.assertIn("manifest pkg", (out / "lean-c" / "LeanNative_Native.c").read_text())
        self.assertTrue((out / "lib" / "libleancpp.a").is_file())

    def test_omits_and_cleans_up_leancov_when_absent_from_manifest(self):
        app = self.work / "app"
        leancov = self.work / "leancov"
        ln_pkg = self.work / "leannative-pkg"
        out = self.work / "out"

        self.make_leancov_pkg(leancov)
        self.make_leannative_pkg(ln_pkg)
        app.mkdir(parents=True)
        (app / "lakefile.toml").write_text('name = "clean"\n')
        self.make_pkg_module(app, "Clean", "import LeanNative.Native\n", "/* Clean C */\n")

        # First run WITH leancov so we also verify stale cleanup on switch back to clean.
        (app / "lake-manifest.json").write_text(json.dumps({
            "version": "1.3.0",
            "packagesDir": ".lake/packages",
            "packages": [
                {"type": "path", "name": "leannative", "dir": str(ln_pkg)},
                {"type": "path", "name": "leancov", "dir": str(leancov)},
            ],
        }))
        res1 = self.run_script(app, "Clean", out)
        self.assertEqual(res1.returncode, 0, res1.stderr)
        self.assertTrue((out / "lean-c" / "leancov_rt.c").is_file())
        self.assertTrue((out / "lib" / "libleancpp.a").is_file())

        # Second run WITHOUT leancov: leancov_rt.c and libleancpp.a must both be removed.
        (app / "lake-manifest.json").write_text(json.dumps({
            "version": "1.3.0",
            "packagesDir": ".lake/packages",
            "packages": [
                {"type": "path", "name": "leannative", "dir": str(ln_pkg)},
            ],
        }))
        res2 = self.run_script(app, "Clean", out)
        self.assertEqual(res2.returncode, 0, res2.stderr)
        self.assertFalse((out / "lean-c" / "leancov_rt.c").exists())
        self.assertFalse((out / "lib" / "libleancpp.a").exists())

    def test_fails_loudly_when_leancov_runtime_c_is_missing(self):
        app = self.work / "app"
        leancov = self.work / "leancov-broken"
        ln_pkg = self.work / "leannative-pkg"
        out = self.work / "out"

        self.make_leancov_pkg(leancov, include_rt=False)
        self.make_leannative_pkg(ln_pkg)
        app.mkdir(parents=True)
        (app / "lakefile.toml").write_text('name = "broken"\n')
        (app / "lake-manifest.json").write_text(json.dumps({
            "version": "1.3.0",
            "packagesDir": ".lake/packages",
            "packages": [
                {"type": "path", "name": "leannative", "dir": str(ln_pkg)},
                {"type": "path", "name": "leancov", "dir": str(leancov)},
            ],
        }))
        self.make_pkg_module(app, "Broken", "import LeanNative.Native\n", "/* Broken C */\n")

        res = self.run_script(app, "Broken", out)
        self.assertNotEqual(res.returncode, 0)
        self.assertIn("missing leancov runtime", res.stderr)

    def test_build_ios_resolves_relative_ios_dir_with_out_of_tree_staged_app(self):
        # Verify build-ios computes --native and --build relative to the caller's IOS_DIR even when
        # IOS_DIR is passed as a relative path and APP_DIR is an out-of-tree staged directory.
        repo = self.work / "repo"
        ios_dir = repo / "LeanApp" / "ios"
        ios_dir.mkdir(parents=True)
        staged_app = self.work / "stage" / "LeanApp"
        leancov = self.work / "leancov"
        ln_pkg = self.work / "leannative-pkg"
        out = self.work / "stage" / "ios-out"
        recorded_args = self.work / "ios-project-args.txt"

        self.make_leancov_pkg(leancov)
        self.make_leannative_pkg(ln_pkg)
        staged_app.mkdir(parents=True)
        (staged_app / "lakefile.toml").write_text('name = "stagedapp"\n')
        (staged_app / "lake-manifest.json").write_text(json.dumps({
            "version": "1.3.0",
            "packagesDir": ".lake/packages",
            "packages": [
                {"type": "path", "name": "leannative", "dir": str(ln_pkg)},
                {"type": "path", "name": "leancov", "dir": str(leancov)},
            ],
        }))
        self.make_pkg_module(
            staged_app,
            "StagedApp",
            "import LeanNative.Native\nimport LeanCov.DoSyntax\n",
            "/* StagedApp C */\n",
        )

        # Fake lake that records the arguments passed to `lake exe ios-project ...`
        fake_bin = self.work / "build-ios-bin"
        fake_bin.mkdir()
        shutil.copy(self.fake_bin / "elan", fake_bin / "elan")
        lake = fake_bin / "lake"
        lake.write_text(
            "#!/bin/sh\n"
            "if [ \"$1\" = build ]; then exit 0; fi\n"
            "if [ \"$1\" = exe ] && [ \"$2\" = leannative-shell ]; then\n"
            "  mkdir -p \"$3\"\n"
            "  printf '// stub shell\\n' > \"$3/LNApp.m\"\n"
            "  exit 0\n"
            "fi\n"
            "if [ \"$1\" = exe ] && [ \"$2\" = ios-project ]; then\n"
            f"  printf '%s\\n' \"$@\" > \"{recorded_args}\"\n"
            "  mkdir -p \"$(dirname \"$3\")\"\n"
            "  printf '{}' > \"$3\"\n"
            "  exit 0\n"
            "fi\n"
            "exit 1\n"
        )
        lake.chmod(0o755)

        # Fake xcodegen via a copy of framework/native with a stub install-xcodegen
        (self.work / "fw" / "lean").mkdir(parents=True)
        native_copy = self.work / "fw" / "native"
        shutil.copytree(ROOT / "native", native_copy)
        fake_xcodegen = fake_bin / "xcodegen"
        fake_xcodegen.write_text("#!/bin/sh\nexit 0\n")
        fake_xcodegen.chmod(0o755)
        (native_copy / "ci" / "install-xcodegen").write_text(f"#!/bin/sh\necho \"{fake_xcodegen}\"\n")
        (native_copy / "ci" / "install-xcodegen").chmod(0o755)

        env = os.environ.copy()
        env["PATH"] = f"{fake_bin}:{env.get('PATH', '')}"
        env["APP_DIR"] = str(staged_app)
        env["APP_ROOT"] = "StagedApp"
        env["SCHEME"] = "StagedApp"
        env["IOS_DIR"] = "LeanApp/ios"
        env["OUT"] = str(out)
        env["PREPARE_ONLY"] = "1"
        res = subprocess.run(
            [str(native_copy / "ci" / "build-ios"), "Debug", "iossim"],
            cwd=repo,
            env=env,
            capture_output=True,
            text=True,
        )
        self.assertEqual(res.returncode, 0, res.stdout + res.stderr)
        args = recorded_args.read_text().splitlines()
        native_rel = args[args.index("--native") + 1]
        build_rel = args[args.index("--build") + 1]
        self.assertEqual((ios_dir / native_rel).resolve(), native_copy.resolve())
        self.assertEqual((ios_dir / build_rel).resolve(), out.resolve())
        self.assertTrue((out / "lean-c" / "leancov_rt.c").is_file())

    def test_retargets_lean_438_cadical_and_crypto_when_present(self):
        tc438 = self.work / "tc438"
        shutil.copytree(self.toolchain, tc438)
        shutil.copy(self.archive, tc438 / "lib" / "lean" / "libcadical.a")
        shutil.copy(self.archive, tc438 / "lib" / "libcrypto.a")

        fake_bin = self.work / "bin438"
        fake_bin.mkdir()
        shutil.copy(self.fake_bin / "lake", fake_bin / "lake")
        elan = fake_bin / "elan"
        elan.write_text(
            f"#!/bin/sh\nif [ \"$1\" = which ] && [ \"$2\" = lean ]; then\n"
            f"  echo \"{tc438 / 'bin' / 'lean'}\"\n  exit 0\nfi\nexit 1\n"
        )
        elan.chmod(0o755)

        ln_pkg = self.work / "leannative-pkg"
        self.make_leannative_pkg(ln_pkg)
        app = self.work / "app438"
        app.mkdir(parents=True)
        (app / "lakefile.toml").write_text('name = "app438"\n')
        (app / "lake-manifest.json").write_text(json.dumps({
            "version": "1.3.0",
            "packagesDir": ".lake/packages",
            "packages": [{"type": "path", "name": "leannative", "dir": str(ln_pkg)}],
        }))
        self.make_pkg_module(app, "App438", "import LeanNative.Native\n", "/* App438 C */\n")
        out = self.work / "out438"

        env = os.environ.copy()
        env["PATH"] = f"{fake_bin}:{env.get('PATH', '')}"
        res = subprocess.run(
            [str(SCRIPT), str(app), "App438", str(out), "iossim"],
            env=env,
            capture_output=True,
            text=True,
        )
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertTrue((out / "lib" / "libcadical.a").is_file())
        self.assertTrue((out / "lib" / "libcrypto.a").is_file())

    def test_maccatalyst_builds_arm64_only_without_x86_prefix(self):
        tc438 = self.work / "tc438_cat"
        shutil.copytree(self.toolchain, tc438)
        shutil.copy(self.archive, tc438 / "lib" / "lean" / "libcadical.a")
        shutil.copy(self.archive, tc438 / "lib" / "libcrypto.a")

        fake_bin = self.work / "bin438_cat"
        fake_bin.mkdir()
        shutil.copy(self.fake_bin / "lake", fake_bin / "lake")
        elan = fake_bin / "elan"
        elan.write_text(
            f"#!/bin/sh\nif [ \"$1\" = which ] && [ \"$2\" = lean ]; then\n"
            f"  echo \"{tc438 / 'bin' / 'lean'}\"\n  exit 0\nfi\nexit 1\n"
        )
        elan.chmod(0o755)

        ln_pkg = self.work / "leannative-pkg"
        self.make_leannative_pkg(ln_pkg)
        app = self.work / "app_cat"
        app.mkdir(parents=True)
        (app / "lakefile.toml").write_text('name = "app_cat"\n')
        (app / "lake-manifest.json").write_text(json.dumps({
            "version": "1.3.0",
            "packagesDir": ".lake/packages",
            "packages": [{"type": "path", "name": "leannative", "dir": str(ln_pkg)}],
        }))
        self.make_pkg_module(app, "AppCat", "import LeanNative.Native\n", "/* AppCat C */\n")
        out = self.work / "out_cat"

        env = os.environ.copy()
        env.pop("LEAN_X86_64_PREFIX", None)
        env["PATH"] = f"{fake_bin}:{env.get('PATH', '')}"
        res = subprocess.run(
            [str(SCRIPT), str(app), "AppCat", str(out), "maccatalyst"],
            env=env,
            capture_output=True,
            text=True,
        )
        self.assertEqual(res.returncode, 0, res.stderr)
        for lib in ("libLean.a", "libStd.a", "libInit.a", "libleanrt.a", "libuv.a", "libgmp.a", "libcadical.a", "libcrypto.a"):
            self.assertTrue((out / "lib" / lib).is_file(), f"missing {lib}")

    def test_shell_scripts_have_valid_bash_syntax(self):
        for script in [SCRIPT, BUILD_IOS, UI_TESTS]:
            res = subprocess.run(["bash", "-n", str(script)], capture_output=True, text=True)
            self.assertEqual(res.returncode, 0, f"{script}: {res.stderr}")


if __name__ == "__main__":
    unittest.main()
