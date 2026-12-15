"""Tests for the freestanding framebuffer engine and fb-journeys CI runner."""
import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
FB_DIR = ROOT / "native" / "fb"
SCRIPT = ROOT / "native" / "ci" / "fb-journeys"


class FramebufferJourneysTest(unittest.TestCase):
    def test_fb_journeys_script_syntax_and_executable(self):
        self.assertTrue(SCRIPT.is_file(), f"missing {SCRIPT}")
        self.assertTrue(os.access(SCRIPT, os.X_OK), f"{SCRIPT} must be executable")
        res = subprocess.run(["bash", "-n", str(SCRIPT)], text=True, capture_output=True)
        self.assertEqual(res.returncode, 0, f"bash -n failed:\n{res.stderr}")

    def test_fb_core_unit_and_negative_controls(self):
        tmp = Path(tempfile.mkdtemp())
        try:
            exe = tmp / "test_fb_core"
            cmd = [
                "/usr/bin/clang",
                "-std=c99",
                "-O2",
                "-Wall",
                "-Wextra",
                "-Werror",
                f"-I{FB_DIR}",
                str(FB_DIR / "ln_ttf.c"),
                str(FB_DIR / "ln_fb_core.c"),
                str(FB_DIR / "test_fb_core.c"),
                "-o",
                str(exe),
            ]
            build = subprocess.run(cmd, text=True, capture_output=True)
            self.assertEqual(build.returncode, 0, f"build failed:\n{build.stdout}\n{build.stderr}")
            run = subprocess.run([str(exe)], text=True, capture_output=True)
            self.assertEqual(run.returncode, 0, f"test_fb_core failed:\n{run.stdout}\n{run.stderr}")
        finally:
            shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    unittest.main()
