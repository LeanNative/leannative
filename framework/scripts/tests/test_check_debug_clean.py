"""Tests for framework/native/ci/check-debug-clean.

Compiles minimal C fixtures with clang on macOS (one clean Release fixture and fixtures carrying
`LNDebugInspector` and/or `LEANNATIVE_INSPECTOR_PORT`, including in `<Name>.debug.dylib`) and verifies
`check-debug-clean` passes only when neither symbol nor string is present.
"""
import plistlib
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[2] / "native" / "ci" / "check-debug-clean"


class CheckDebugClean(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = Path(tempfile.mkdtemp())
        (cls.tmp / "clean.c").write_text(
            "int main(void) { return 0; }\n"
        )
        (cls.tmp / "debug_sym.c").write_text(
            "int LNDebugInspector_startIfConfigured(void) { return 1; }\n"
            "int main(void) { return LNDebugInspector_startIfConfigured(); }\n"
        )
        (cls.tmp / "debug_str.c").write_text(
            "const char *port_env = \"LEANNATIVE_INSPECTOR_PORT\";\n"
            "int main(void) { return port_env[0] == 'L' ? 0 : 1; }\n"
        )
        (cls.tmp / "debug_dylib.c").write_text(
            "const char *ln_dbg_env(void) { return \"LEANNATIVE_INSPECTOR_PORT\"; }\n"
            "int LNDebugInspector(void) { return 42; }\n"
        )
        for name in ("clean", "debug_sym", "debug_str"):
            subprocess.run(
                ["xcrun", "clang", "-arch", "arm64", str(cls.tmp / f"{name}.c"), "-o", str(cls.tmp / name)],
                check=True,
            )
        subprocess.run(
            [
                "xcrun", "clang", "-arch", "arm64", "-dynamiclib",
                str(cls.tmp / "debug_dylib.c"),
                "-o", str(cls.tmp / "App.debug.dylib"),
            ],
            check=True,
        )

    @classmethod
    def tearDownClass(cls):
        shutil.rmtree(cls.tmp)

    def make_app(self, binary_name, catalyst=False, with_debug_dylib=False):
        app_dir = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, app_dir)
        app = app_dir / "App.app"
        contents = app / "Contents" if catalyst else app
        exe = contents / "MacOS" / "App" if catalyst else app / "App"
        exe.parent.mkdir(parents=True)
        shutil.copy(self.tmp / binary_name, exe)
        if with_debug_dylib:
            shutil.copy(self.tmp / "App.debug.dylib", exe.parent / "App.debug.dylib")
        with open(contents / "Info.plist", "wb") as f:
            plistlib.dump({"CFBundleExecutable": "App"}, f, fmt=plistlib.FMT_BINARY)
        return app

    def run_check(self, target):
        r = subprocess.run([str(SCRIPT), str(target)], capture_output=True, text=True)
        return r.returncode, r.stdout + r.stderr

    def test_clean_binary_passes(self):
        code, out = self.run_check(self.tmp / "clean")
        self.assertEqual(code, 0, out)
        self.assertIn("debug-clean: 0 matches", out)

    def test_clean_ios_app_passes(self):
        code, out = self.run_check(self.make_app("clean"))
        self.assertEqual(code, 0, out)

    def test_clean_catalyst_app_passes(self):
        code, out = self.run_check(self.make_app("clean", catalyst=True))
        self.assertEqual(code, 0, out)

    def test_debug_symbol_fails(self):
        code, out = self.run_check(self.make_app("debug_sym"))
        self.assertEqual(code, 1, out)
        self.assertIn("LNDebugInspector", out)

    def test_debug_string_fails(self):
        code, out = self.run_check(self.make_app("debug_str"))
        self.assertEqual(code, 1, out)
        self.assertIn("LEANNATIVE_INSPECTOR_PORT", out)

    def test_debug_dylib_fails(self):
        code, out = self.run_check(self.make_app("clean", with_debug_dylib=True))
        self.assertEqual(code, 1, out)
        self.assertIn("App.debug.dylib", out)
        self.assertIn("LNDebugInspector", out)
        self.assertIn("LEANNATIVE_INSPECTOR_PORT", out)

    def test_raw_debug_binary_fails(self):
        code, out = self.run_check(self.tmp / "debug_str")
        self.assertEqual(code, 1, out)
        self.assertIn("LEANNATIVE_INSPECTOR_PORT", out)


if __name__ == "__main__":
    unittest.main()
