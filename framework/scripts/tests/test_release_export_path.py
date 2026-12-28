"""The release's export finds Apple's rsync, whatever Homebrew has linked.

`xcodebuild -exportArchive` copies with /usr/bin/rsync, which starts the `rsync` that PATH finds first as its
other half. An owner's Mac may have Homebrew's there, which refuses Apple's `--extended-attributes`: the export then
ends in "exportArchive Copy failed". These run the export step's own PATH line against a stand-in for Homebrew's.
"""
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

WORKFLOW = Path(__file__).resolve().parents[3] / ".github" / "workflows" / "ios-release.yml"

STAND_IN = """#!/bin/sh
for a; do
  if [ "$a" = --extended-attributes ]; then
    echo "rsync: on remote machine: --extended-attributes: unknown option" >&2
    exit 1
  fi
done
exec /usr/bin/rsync "$@"
"""


def path_line(text: str) -> str:
    """The `export PATH=` line of the step that exports, which must come before xcodebuild; empty for none."""
    steps = [s for s in text.split("\n      - ") if "xcodebuild -exportArchive" in s]
    if len(steps) != 1:
        raise AssertionError(f"{len(steps)} steps export an archive, not 1")
    before = steps[0].split("xcodebuild -exportArchive")[0]
    lines = [line.strip() for line in before.splitlines() if line.strip().startswith("export PATH=")]
    return lines[-1] if lines else ""


class ReleaseExportPathTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir = Path(tmp.name)
        self.brew = self.dir / "homebrew"
        self.brew.mkdir()
        rsync = self.brew / "rsync"
        rsync.write_text(STAND_IN, encoding="utf-8")
        rsync.chmod(0o755)

    def run_with(self, line: str, command: str):
        env = {**os.environ, "PATH": f"{self.brew}:/usr/bin:/bin"}
        return subprocess.run(
            ["/bin/bash", "-c", f"set -euo pipefail\n{line}\n{command}"],
            cwd=self.dir, env=env, capture_output=True, text=True, timeout=60,
        )

    def test_the_export_step_puts_the_systems_tools_first(self):
        found = self.run_with(path_line(WORKFLOW.read_text(encoding="utf-8")), 'echo "${PATH%%:*}"; echo "$PATH"')
        first, path = found.stdout.splitlines()
        self.assertEqual(first, "/usr/bin")
        self.assertIn(str(self.brew), path.split(":"), "the rest of PATH is kept")

    @unittest.skipUnless(sys.platform == "darwin", "Apple's rsync is on a Mac")
    def test_xcodes_copy_works_with_another_rsync_linked(self):
        (self.dir / "from").mkdir()
        (self.dir / "from" / "file").write_text("copied", encoding="utf-8")
        copy = "/usr/bin/rsync -8aPhhE from to"
        without = self.run_with("", copy)
        self.assertNotEqual(without.returncode, 0, "the stand-in no longer shows the failure this guards against")
        self.assertIn("--extended-attributes: unknown option", without.stderr)
        fixed = self.run_with(path_line(WORKFLOW.read_text(encoding="utf-8")), copy)
        self.assertEqual(fixed.returncode, 0, fixed.stderr)
        self.assertEqual((self.dir / "to" / "from" / "file").read_text(encoding="utf-8"), "copied")


if __name__ == "__main__":
    unittest.main()
