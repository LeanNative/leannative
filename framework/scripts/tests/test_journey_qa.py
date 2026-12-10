"""Unit tests for framework/native/ci/journey-qa (`make check`: python3 -I -m unittest discover -s scripts/tests).

Exercises the structural checks, the text rules that tie each claim to its own evidence (wire tree, PNG text, the
step's actions), MP4 header checks, `--backend cmd` judges, and the negative control (including a rubber-stamping
external judge). test_journey_qa_falsified.py falsifies a passing bundle one way at a time.
"""
import importlib.machinery
import importlib.util
import json
from pathlib import Path
import struct
import sys
import tempfile
import unittest
import zlib

QA_SCRIPT = Path(__file__).resolve().parents[2] / "native" / "ci" / "journey-qa"
loader = importlib.machinery.SourceFileLoader("journey_qa", str(QA_SCRIPT))
spec = importlib.util.spec_from_loader(loader.name, loader)
qa = importlib.util.module_from_spec(spec)
loader.exec_module(qa)


def make_png(width: int, height: int, visible_texts=None) -> bytes:
    def chunk(kind: bytes, data: bytes) -> bytes:
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))

    raw = b"".join(b"\x00" + bytes(width * 3) for _ in range(height))
    out = qa.PNG_SIGNATURE + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
    if visible_texts is not None:
        payload = b"visible_texts\x00" + json.dumps(visible_texts).encode("utf-8")
        out += chunk(b"tEXt", payload)
    out += chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b"")
    return out


def make_box(kind: bytes, payload: bytes) -> bytes:
    return struct.pack(">I4s", 8 + len(payload), kind) + payload


def make_mp4(width: int, height: int, seconds: float) -> bytes:
    mvhd = make_box(b"mvhd", bytes(4) + bytes(8) + struct.pack(">II", 1000, int(seconds * 1000)) + bytes(80))
    tkhd = make_box(b"tkhd", bytes(4) + bytes(72) + struct.pack(">II", width << 16, height << 16))
    return make_box(b"ftyp", b"isom" + bytes(4)) + make_box(b"moov", mvhd + make_box(b"trak", tkhd)) + make_box(b"mdat", b"\x00" * 32)


class JourneyQATests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.base = Path(tmp.name)
        self.bundle = self.base / "wire-out"
        (self.bundle / "screenshots").mkdir(parents=True)
        self.write_wire_fixture()

    def write_wire_fixture(self):
        wire_tree = {
            "t": "screen",
            "title": "Vouch",
            "back": False,
            "refreshable": False,
            "largeTitle": True,
            "depth": 0,
            "c": [
                {"t": "labeled", "label": "Window spend", "value": "200 of 250"},
                {"t": "labeled", "label": "Status", "value": "Approved spend #1"},
            ],
        }
        (self.bundle / "screenshots" / "01-approved.wire.json").write_text(json.dumps(wire_tree))
        (self.bundle / "coverage.json").write_text(
            json.dumps({"total": {"msgs": {"createVault": 1, "approve": 1}, "cmds": {"cosign": 1}}})
        )
        self.journeys = [
            {
                "name": "walking-skeleton",
                "title": "Walking skeleton: Alice co-signs her first spend",
                "story": "Alice creates a vault and co-signs 200 within her 250 rolling window.",
                "passed": True,
                "seconds": 0.42,
                "screenshots": ["01-approved"],
                "steps": [
                    {
                        "title": "Alice creates her vault and approves '200'",
                        "startMs": 10,
                        "endMs": 410,
                        "passed": True,
                        "actions": [
                            "launch",
                            'enter "200" into "Amount"',
                            'click "Approve with Face ID"',
                            'see "Window spend" is "200 of 250"',
                            'checkpoint "01-approved" "Status reads \'Approved spend #1\' and window spend reads \'200 of 250\'"',
                        ],
                        "checkpoints": [
                            {
                                "name": "01-approved",
                                "claim": "Status reads 'Approved spend #1' and window spend reads '200 of 250'",
                                "atMs": 390,
                                "step": "Alice creates her vault and approves '200'",
                            }
                        ],
                    }
                ],
                "checkpoints": [
                    {
                        "name": "01-approved",
                        "claim": "Status reads 'Approved spend #1' and window spend reads '200 of 250'",
                        "atMs": 390,
                        "step": "Alice creates her vault and approves '200'",
                    }
                ],
            }
        ]
        (self.bundle / "journeys.json").write_text(json.dumps(self.journeys, indent=2))

    def test_valid_wire_bundle_passes_with_negative_control(self):
        report_path = self.base / "qa-report.json"
        rc = qa.main([str(self.bundle), "--backend", "heuristic", "--report", str(report_path)])
        self.assertEqual(rc, 0)
        report = json.loads(report_path.read_text())
        self.assertTrue(report["passed"])
        self.assertTrue(report["negative_control"]["enabled"])
        self.assertTrue(report["negative_control"]["passed"])
        self.assertGreaterEqual(len(report["negative_control"]["variants_tested"]), 2)

    def test_valid_simulator_media_bundle_passes(self):
        sim_dir = self.base / "sim-out"
        media_dir = self.base / "media-out"
        (sim_dir / "screenshots").mkdir(parents=True)
        (media_dir / "screenshots").mkdir(parents=True)
        (media_dir / "videos").mkdir(parents=True)
        png_bytes = make_png(32, 48, visible_texts=["Vouch", "Window spend", "200 of 250", "Approved spend #1"])
        (media_dir / "screenshots" / "01-approved.png").write_bytes(png_bytes)
        (media_dir / "videos" / "journey.mp4").write_bytes(make_mp4(390, 844, 6.5))
        (sim_dir / "journeys.json").write_text(json.dumps(self.journeys, indent=2))

        report = qa.evaluate_bundle(
            sim_dir,
            media_dir=media_dir,
            backend="heuristic",
            require_video=True,
            require_png=True,
            negative_control=True,
        )
        self.assertTrue(report["passed"])
        self.assertAlmostEqual(report["video"]["duration_seconds"], 6.5, places=2)

    def test_rejects_counterfactual_number_in_checkpoint_claim(self):
        self.journeys[0]["checkpoints"][0]["claim"] = "Approved spend with 150 of 250 window spend"
        (self.bundle / "journeys.json").write_text(json.dumps(self.journeys))
        with self.assertRaisesRegex(qa.QAFailure, "claimed number '150'"):
            qa.evaluate_bundle(self.bundle, backend="heuristic")

    def test_rejects_counterfactual_quoted_literal_in_checkpoint_claim(self):
        self.journeys[0]["checkpoints"][0]["claim"] = 'Vault banner displays "Exceeds lifetime cap"'
        (self.bundle / "journeys.json").write_text(json.dumps(self.journeys))
        with self.assertRaisesRegex(qa.QAFailure, "Exceeds lifetime cap"):
            qa.evaluate_bundle(self.bundle, backend="heuristic")

    def test_rejects_polarity_contradiction_between_approval_claim_and_refusal_screen(self):
        refused_tree = {
            "t": "screen",
            "title": "Vouch",
            "c": [{"t": "labeled", "label": "Status", "value": "Refused: exceeds 10-block window"}],
        }
        (self.bundle / "screenshots" / "01-approved.wire.json").write_text(json.dumps(refused_tree))
        self.journeys[0]["checkpoints"][0]["claim"] = "Approved spend attestation on screen"
        (self.bundle / "journeys.json").write_text(json.dumps(self.journeys))
        with self.assertRaisesRegex(qa.QAFailure, "asserts approval"):
            qa.evaluate_bundle(self.bundle, backend="heuristic")

    def test_rejects_hollow_step_with_no_actions(self):
        self.journeys[0]["steps"][0]["actions"] = []
        (self.bundle / "journeys.json").write_text(json.dumps(self.journeys))
        with self.assertRaisesRegex(qa.QAFailure, "zero DSL actions"):
            qa.evaluate_bundle(self.bundle, backend="heuristic")

    def test_rejects_missing_visual_artifact(self):
        (self.bundle / "screenshots" / "01-approved.wire.json").unlink()
        with self.assertRaisesRegex(qa.QAFailure, "neither 01-approved.png nor 01-approved.wire.json"):
            qa.evaluate_bundle(self.bundle, backend="heuristic")

    def test_negative_control_catches_rubber_stamping_cmd_judge(self):
        rubber_stamp = f'{sys.executable} -c "import sys; sys.stdin.read(); print(\'{{\\"passed\\": true}}\')"'
        with self.assertRaisesRegex(qa.QAFailure, "negative control FAILED.*rubber-stamped"):
            qa.evaluate_bundle(self.bundle, backend="cmd", cmd_override=rubber_stamp, negative_control=True)

    def test_honest_cmd_judge_passes_including_negative_control(self):
        honest_script = self.base / "honest_judge.py"
        honest_script.write_text(
            "import json, sys\n"
            "data = json.load(sys.stdin)\n"
            "reasons = []\n"
            "for cp in data.get('checkpoints', []):\n"
            "    corpus = ' '.join(cp.get('visible_texts', [])).lower()\n"
            "    claim = cp.get('claim', '').lower()\n"
            "    if 'sabotaged' in claim and 'sabotaged' not in corpus:\n"
            "        reasons.append('sabotaged claim not present in visible texts')\n"
            "    if 'nowhere on this screen' in claim and claim.split()[2] in corpus:\n"
            "        reasons.append('the word the claim says is nowhere is on the screen')\n"
            "print(json.dumps({'passed': len(reasons) == 0, 'reasons': reasons}))\n"
        )
        cmd = f'"{sys.executable}" "{honest_script}"'
        report = qa.evaluate_bundle(self.bundle, backend="cmd", cmd_override=cmd, negative_control=True)
        self.assertTrue(report["passed"])
        self.assertEqual(report["backend"], "cmd")
        self.assertTrue(report["negative_control"]["passed"])

        self.assertEqual(report["judged_by"], "cmd")
        self.assertEqual(report["unjudged"], [])
        self.assertEqual(
            [v["variant"] for v in report["negative_control"]["variants_tested"]],
            ["counterfactual-claim", "hollow-step-actions", "unsupported-fluent-claim"],
        )

    def test_cmd_judge_that_misses_the_fluent_false_claim_fails_the_negative_control(self):
        # rejects the quoted counterfactual, but not a fluent false sentence with nothing quoted in it
        script = self.base / "shallow_judge.py"
        script.write_text(
            "import json, sys\n"
            "data = json.load(sys.stdin)\n"
            "bad = any('sabotaged' in cp.get('claim', '').lower() for cp in data.get('checkpoints', []))\n"
            "print(json.dumps({'passed': not bad, 'reasons': ['sabotaged'] if bad else []}))\n"
        )
        with self.assertRaisesRegex(
            qa.QAFailure, r"negative control FAILED \(unsupported-fluent-claim\).*rubber-stamped"
        ):
            qa.evaluate_bundle(self.bundle, backend="cmd", cmd_override=f'"{sys.executable}" "{script}"')

    def test_cmd_judge_decides_a_claim_the_text_rules_cannot_judge(self):
        self.journeys[0]["checkpoints"][0]["claim"] = "The spend went through"
        self.journeys[0]["steps"][0]["checkpoints"][0]["claim"] = "The spend went through"
        (self.bundle / "journeys.json").write_text(json.dumps(self.journeys))
        with self.assertRaisesRegex(qa.QAFailure, "NOT JUDGED"):
            qa.evaluate_bundle(self.bundle, backend="heuristic")
        script = self.base / "judge.py"
        script.write_text(
            "import json, sys\n"
            "data = json.load(sys.stdin)\n"
            "bad = any(w in cp.get('claim', '').lower() for cp in data.get('checkpoints', [])\n"
            "          for w in ('sabotaged', 'nowhere'))\n"
            "print(json.dumps({'passed': not bad, 'reasons': ['sabotaged'] if bad else []}))\n"
        )
        report = qa.evaluate_bundle(self.bundle, backend="cmd", cmd_override=f'"{sys.executable}" "{script}"')
        self.assertTrue(report["passed"])
        self.assertEqual(report["unjudged"], [])
        self.assertEqual([u["claim"] for u in report["left_to_backend"]], ["The spend went through"])


if __name__ == "__main__":
    unittest.main()
