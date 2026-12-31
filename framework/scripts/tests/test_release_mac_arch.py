"""The Mac's release needs nothing for Intel Macs: the pinned toolchain has no x86_64 libraries for macOS, and a step that
asked for them ended every Mac release before anything was built."""
import unittest
from pathlib import Path

WORKFLOW = Path(__file__).resolve().parents[3] / ".github" / "workflows" / "ios-release.yml"


class ReleaseMacArchTests(unittest.TestCase):
    def test_no_step_fetches_or_uses_intel_libraries(self):
        text = WORKFLOW.read_text(encoding="utf-8")
        for name in ("fetch_lean_x86_64", "LEAN_X86_64_PREFIX"):
            self.assertNotIn(name, text)


if __name__ == "__main__":
    unittest.main()
