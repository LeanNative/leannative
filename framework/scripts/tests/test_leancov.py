"""Unit tests for framework/native/ci/leancov (`make check`: python3 -I -m unittest discover -s scripts/tests).

The config reader against LeanCov's leancov.toml subset, the `leancov stage` arguments it builds (which must be
the ones LeanCov's own `leancov test` builds), the report's arguments, the env lines CI reads, and check-clean.
"""
import importlib.machinery
import importlib.util
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

SCRIPT = Path(__file__).resolve().parents[2] / "native" / "ci" / "leancov"
loader = importlib.machinery.SourceFileLoader("leancov_ci", str(SCRIPT))
spec = importlib.util.spec_from_loader(loader.name, loader)
lc = importlib.util.module_from_spec(spec)
loader.exec_module(lc)

# winnowwallet/winnow-lean's leancov.toml, cut down: two packages, one depending on the other, and suites
WINNOW = """
[leancov]
out = "build/leancov"   # where everything goes
jobs = 4
sort = "cog"
top = 20
html = true
min_cov = 75.0

[[package]]
name = "lean"
pkg = "Lean"
src_dirs = ["Winnow"]
prefix = "Lean"
exclude = [
  "Proofs/", "Spec/", "Test.lean",  # proofs and tests are not measured
  "Secp.lean"
]

[[package]]
name = "app"
pkg = "LeanApp"
src_dirs = ["WinnowApp"]
prefix = "LeanApp"
deps = ["winnow=lean"]
exclude = ["Project.lean", "Journeys.lean"]

[[suite]]
name = "secpct-test"
package = "lean"
args = ["2000"]
fast = true

[[suite]]
name = "records-test"
package = "app"
"""


class ConfigTests(unittest.TestCase):
    def test_reads_tables_arrays_comments_and_defaults(self):
        cfg = lc.parse_config(WINNOW)
        self.assertEqual(cfg["leancov"]["out"], "build/leancov")
        self.assertEqual(cfg["leancov"]["min_cov"], 75.0)
        self.assertEqual(cfg["leancov"]["html"], True)
        self.assertEqual([p["name"] for p in cfg["package"]], ["lean", "app"])
        self.assertEqual(cfg["package"][0]["exclude"], ["Proofs/", "Spec/", "Test.lean", "Secp.lean"])
        self.assertEqual(cfg["suite"][0]["args"], ["2000"])
        self.assertEqual(cfg["suite"][1]["target"], "records-test")

    def test_rejects_what_leancov_would_reject(self):
        for bad in ('[leancov]\nouts = "x"\n', '[[package]]\npkg = "."\n', '[[suite]]\nname = "t"\n',
                    '[[package]]\nname = "a"\nexclude = ["a" "b"]\n', '[[package]]\nname = "a"\nsrc_dirs = [1]\n',
                    '[other]\n', '[[package]]\nname = "a"\nexclude = ["x",\n'):
            with self.assertRaises(lc.ConfigError, msg=bad):
                lc.parse_config(bad)

    def test_hash_inside_a_string_is_not_a_comment(self):
        cfg = lc.parse_config('[[package]]\nname = "a#b"\nexclude = ["#x", \'y#\']\n')
        self.assertEqual(cfg["package"][0]["name"], "a#b")
        self.assertEqual(cfg["package"][0]["exclude"], ["#x", "y#"])


class ProjectTests(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.tmp)
        (self.tmp / "LeanApp").mkdir()
        (self.tmp / "Lean").mkdir()
        (self.tmp / "leancov.toml").write_text(WINNOW)
        self.project = lc.Project(self.tmp / "leancov.toml")
        self.out = self.tmp.resolve() / "build" / "leancov"

    def test_stage_arguments_are_leancov_tests_own(self):
        lean, app = self.project.packages()
        self.assertEqual(self.project.stage_args(0, lean, Path("/lc")), [
            "--pkg", str(self.tmp.resolve() / "Lean"), "--out", str(self.out / "lean"),
            "--sites", str(self.out / "sites.json"), "--leancov", "/lc", "--prefix", "Lean",
            "--src-dir", "Winnow", "--exclude", "Proofs/", "--exclude", "Spec/", "--exclude", "Test.lean",
            "--exclude", "Secp.lean"])
        args = self.project.stage_args(1, app, None)
        self.assertIn("--append-sites", args)
        self.assertNotIn("--leancov", args)
        # a dependency named by package is the staged copy of that package
        self.assertEqual(args[args.index("--dep") + 1], f"winnow={self.out / 'lean'}")

    def test_app_package_is_found_by_directory(self):
        self.assertEqual(self.project.app_package(self.tmp / "LeanApp")["name"], "app")
        with self.assertRaises(lc.ConfigError):
            self.project.app_package(self.tmp)

    def test_report_arguments_carry_the_config_thresholds(self):
        args = self.project.report_args("origin/main", "/repo")
        self.assertEqual(args[args.index("--profile-dir") + 1], str(self.out / "profiles"))
        self.assertEqual(args[args.index("--min-cov") + 1], "75.0")
        self.assertEqual(args[args.index("--git-diff") + 1], "origin/main")
        self.assertEqual(args[args.index("--repo") + 1], "/repo")
        self.assertIn("--markdown", args)
        self.assertIn("--html", args)
        self.assertNotIn("--max-crap", args)

    def test_env_and_sim_env(self):
        out = subprocess.run([str(SCRIPT), "env", str(self.tmp / "leancov.toml"), str(self.tmp / "LeanApp")],
                             capture_output=True, text=True, check=True).stdout
        self.assertIn(f"LEANCOV_APP={self.out / 'app'}\n", out)
        self.assertIn(f"LEANCOV_PROFILES={self.out / 'profiles'}\n", out)
        # sim-env needs the staged sites
        r = subprocess.run([str(SCRIPT), "sim-env", str(self.tmp / "leancov.toml"), "sim"], capture_output=True, text=True)
        self.assertEqual(r.returncode, 2)
        self.out.mkdir(parents=True)
        (self.out / "sites.json").write_text(json.dumps({"sites": [{}, {}, {}]}))
        (self.out / "profiles").mkdir()
        (self.out / "profiles" / "sim.cov").write_text("stale")
        out = subprocess.run([str(SCRIPT), "sim-env", str(self.tmp / "leancov.toml"), "sim"],
                             capture_output=True, text=True, check=True).stdout
        self.assertEqual(out, f"LEAN_COV_FILE={self.out / 'profiles' / 'sim.cov'}\nLEAN_COV_SITES=3\n")
        self.assertFalse((self.out / "profiles" / "sim.cov").exists())

    def test_report_without_profiles_fails(self):
        self.out.mkdir(parents=True)
        (self.out / "sites.json").write_text('{"sites": []}')
        env = dict(os.environ, LEANCOV_ROOT=str(self.tmp))
        (self.tmp / "bin").mkdir()
        (self.tmp / "bin" / "leancov").write_text("#!/bin/sh\nexit 0\n")
        r = subprocess.run([str(SCRIPT), "report", str(self.tmp / "leancov.toml")], capture_output=True, text=True, env=env)
        self.assertEqual(r.returncode, 2)
        self.assertIn("no profiles", r.stderr)


@unittest.skipUnless(shutil.which("cc") and shutil.which("nm"), "needs a C compiler and nm")
class CheckCleanTests(unittest.TestCase):
    def build(self, tmp, source):
        src = Path(tmp) / "m.c"
        src.write_text(source)
        exe = Path(tmp) / "m"
        subprocess.run(["cc", "-o", str(exe), str(src)], check=True)
        return exe

    def test_clean_binary_passes_and_instrumented_one_fails(self):
        with tempfile.TemporaryDirectory() as tmp:
            clean = self.build(tmp, "int main(void) { return 0; }\n")
            r = subprocess.run([str(SCRIPT), "check-clean", str(clean)], capture_output=True, text=True)
            self.assertEqual(r.returncode, 0, r.stderr)
        with tempfile.TemporaryDirectory() as tmp:
            dirty = self.build(tmp, 'void leancov_hit(unsigned i) { (void)i; }\n'
                                    'const char *e = "LEAN_COV_FILE";\nint main(void) { leancov_hit(0); return e[0] == 0; }\n')
            r = subprocess.run([str(SCRIPT), "check-clean", str(dirty)], capture_output=True, text=True)
            self.assertEqual(r.returncode, 1)
            self.assertIn("instrumented", r.stderr)

    def test_an_app_is_every_mach_o_in_it(self):
        # a Debug build: the executable a stub, the code (instrumented) in <name>.debug.dylib
        with tempfile.TemporaryDirectory() as tmp:
            app = Path(tmp) / "Demo.app"
            app.mkdir()
            shutil.copy2(self.build(tmp, "int main(void) { return 0; }\n"), app / "Demo")
            (app / "Info.plist").write_text("<plist/>")
            r = subprocess.run([str(SCRIPT), "check-clean", str(app)], capture_output=True, text=True)
            self.assertEqual(r.returncode, 0, r.stderr)
            shutil.copy2(self.build(tmp, 'void leancov_hit(unsigned i) { (void)i; }\nint main(void) { leancov_hit(0); return 0; }\n'),
                         app / "Demo.debug.dylib")
            r = subprocess.run([str(SCRIPT), "check-clean", str(app)], capture_output=True, text=True)
            self.assertEqual(r.returncode, 1)
            self.assertIn("Demo.debug.dylib", r.stderr)
        with tempfile.TemporaryDirectory() as tmp:
            r = subprocess.run([str(SCRIPT), "check-clean", tmp], capture_output=True, text=True)
            self.assertEqual(r.returncode, 1)
            self.assertIn("no Mach-O", r.stderr)


if __name__ == "__main__":
    unittest.main()
