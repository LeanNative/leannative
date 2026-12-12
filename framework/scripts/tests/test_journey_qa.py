"""Unit tests for framework/native/ci/journey-qa (`make check`: python3 -I -m unittest discover -s scripts/tests).

Exercises the structural checks, the text rules that tie each claim to its own evidence (wire tree, PNG text, the
step's actions), MP4 header checks, `--backend cmd` judges, and the negative control (including a rubber-stamping
external judge). test_journey_qa_falsified.py falsifies a passing bundle one way at a time.
"""
import importlib.machinery
import importlib.util
import json
from pathlib import Path
import platform
import struct
import subprocess
import sys
import tempfile
import unittest
from unittest import mock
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

    def test_rejects_checkpoint_only_step_as_hollow(self):
        # A step containing only `checkpoint` records zero DSL actions while keeping its checkpoint record
        self.journeys[0]["steps"].append(
            {
                "title": "Only captures '01-approved' with no actions",
                "startMs": 410,
                "endMs": 420,
                "passed": True,
                "actions": [],
                "checkpoints": [
                    {
                        "name": "01-approved",
                        "claim": "Status reads 'Approved spend #1' and window spend reads '200 of 250'",
                        "atMs": 415,
                        "step": "Only captures '01-approved' with no actions",
                    }
                ],
            }
        )
        (self.bundle / "journeys.json").write_text(json.dumps(self.journeys))
        with self.assertRaisesRegex(qa.QAFailure, r"recorded zero DSL actions \(hollow step\)"):
            qa.evaluate_bundle(self.bundle, backend="heuristic")

    def test_collect_wire_texts_excludes_hidden_and_offscreen_nodes(self):
        wire_tree = {
            "t": "tabs",
            "labels": ["Home", "HiddenTab"],
            "icons": ["house", "gear"],
            "selected": 0,
            "c": [
                {
                    "t": "screen",
                    "title": "Home",
                    "c": [
                        {
                            "t": "disclosure",
                            "title": "Advanced",
                            "expanded": False,
                            "c": [{"t": "text", "s": "Collapsed secret"}],
                        },
                        {
                            "t": "disclosure",
                            "title": "Expanded",
                            "expanded": True,
                            "c": [{"t": "text", "s": "Visible detail"}],
                        },
                        {
                            "t": "list",
                            "c": [
                                {
                                    "t": "section",
                                    "header": "Rows",
                                    "footer": "",
                                    "c": [
                                        {
                                            "t": "col",
                                            "c": [
                                                {"t": "text", "s": "Visible row"},
                                                {"t": "button", "label": "Reply", "role": "plain", "enabled": True},
                                                {
                                                    "t": "button",
                                                    "label": "SwipeDelete",
                                                    "role": "destructive",
                                                    "enabled": True,
                                                    "decor": {"swipe": "trailing", "menu": False, "pointer": ""},
                                                },
                                                {
                                                    "t": "button",
                                                    "label": "MenuArchive",
                                                    "role": "plain",
                                                    "enabled": True,
                                                    "decor": {"swipe": "none", "menu": True, "pointer": ""},
                                                },
                                                {
                                                    "t": "button",
                                                    "label": "CmdPick",
                                                    "role": "plain",
                                                    "enabled": True,
                                                    "decor": {"swipe": "none", "menu": False, "pointer": "cmd"},
                                                },
                                            ],
                                        }
                                    ],
                                }
                            ],
                        },
                        {
                            "t": "input",
                            "kind": "secure",
                            "label": "Passphrase",
                            "placeholder": "Optional",
                            "value": "hunter2",
                            "submits": False,
                        },
                        {"t": "text", "s": "Explicitly hidden", "hidden": True},
                    ],
                },
                {
                    "t": "screen",
                    "title": "HiddenTab",
                    "c": [{"t": "text", "s": "Off-screen tab body"}],
                },
            ],
        }
        texts = qa.collect_wire_texts(wire_tree)
        self.assertIn("Visible detail", texts)
        self.assertIn("Visible row", texts)
        self.assertIn("Reply", texts)
        self.assertIn("Passphrase", texts)
        for hidden in (
            "Collapsed secret",
            "SwipeDelete",
            "MenuArchive",
            "CmdPick",
            "hunter2",
            "Explicitly hidden",
            "Off-screen tab body",
        ):
            self.assertNotIn(hidden, texts)

        # Checkpoint claiming text from a collapsed disclosure must be rejected by journey-qa
        (self.bundle / "screenshots" / "01-approved.wire.json").write_text(json.dumps(wire_tree))
        self.journeys[0]["checkpoints"][0]["claim"] = "Screen shows 'Collapsed secret'"
        self.journeys[0]["steps"][0]["checkpoints"][0]["claim"] = "Screen shows 'Collapsed secret'"
        (self.bundle / "journeys.json").write_text(json.dumps(self.journeys))
        with self.assertRaisesRegex(qa.QAFailure, "Collapsed secret"):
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

    def _clear_ocr_caches(self):
        qa._OCR_BIN_CACHE.clear()
        qa._OCR_BIN_ERRORS.clear()
        qa._OCR_TEXT_CACHE.clear()

    def test_vision_ocr_compile_failure_is_reported(self):
        self._clear_ocr_caches()
        self.addCleanup(self._clear_ocr_caches)
        broken_src = qa.VISION_OBJC_SOURCE.replace(
            "VNRequestTextRecognitionLevelAccurate",
            "VNRequestRecognitionLevelAccurate",
        )
        self.assertNotEqual(broken_src, qa.VISION_OBJC_SOURCE)

        sim_dir = self.base / "sim-broken-ocr"
        (sim_dir / "screenshots").mkdir(parents=True)
        (sim_dir / "screenshots" / "01-approved.png").write_bytes(make_png(64, 64))
        (sim_dir / "journeys.json").write_text(json.dumps(self.journeys, indent=2))

        pattern = r"(?s)failed to compile.*VNRequestRecognitionLevelAccurate"
        with mock.patch.object(qa, "VISION_OBJC_SOURCE", broken_src):
            if platform.system() == "Darwin":
                with self.assertRaisesRegex(qa.QAFailure, pattern):
                    qa.ensure_vision_ocr_binary()
                with self.assertRaisesRegex(qa.QAFailure, pattern):
                    qa.evaluate_bundle(sim_dir, backend="heuristic", require_png=True)
            else:
                fake_fail = subprocess.CompletedProcess(
                    ["clang"], 1, stdout="", stderr="ocr.m:25:32: error: use of undeclared identifier 'VNRequestRecognitionLevelAccurate'"
                )
                with (
                    mock.patch.object(qa.platform, "system", return_value="Darwin"),
                    mock.patch.object(qa.shutil, "which", return_value="/usr/bin/clang"),
                    mock.patch.object(qa.subprocess, "run", return_value=fake_fail),
                ):
                    with self.assertRaisesRegex(qa.QAFailure, pattern):
                        qa.ensure_vision_ocr_binary()
                    with self.assertRaisesRegex(qa.QAFailure, pattern):
                        qa.evaluate_bundle(sim_dir, backend="heuristic", require_png=True)

    def test_vision_ocr_timeout_and_nonzero_exit_are_reported_and_results_cached(self):
        self._clear_ocr_caches()
        self.addCleanup(self._clear_ocr_caches)
        png_path = self.base / "shot.png"
        png_path.write_bytes(make_png(64, 64))
        fake_bin = self.base / "leannative-vision-ocr"

        with mock.patch.object(qa, "ensure_vision_ocr_binary", return_value=fake_bin):
            with mock.patch.object(
                qa.subprocess,
                "run",
                side_effect=subprocess.TimeoutExpired([str(fake_bin), str(png_path)], qa.OCR_TIMEOUT_SECONDS),
            ):
                with self.assertRaisesRegex(qa.QAFailure, f"timed out after {qa.OCR_TIMEOUT_SECONDS}s"):
                    qa.ocr_png_texts(png_path, 64, 64, {})

            with mock.patch.object(
                qa.subprocess,
                "run",
                return_value=subprocess.CompletedProcess([str(fake_bin)], 1, stdout="", stderr="Vision OCR failed: boom"),
            ):
                with self.assertRaisesRegex(qa.QAFailure, r"exit 1.*boom"):
                    qa.ocr_png_texts(png_path, 64, 64, {})

            ok_proc = subprocess.CompletedProcess([str(fake_bin)], 0, stdout='["Count: 0", "Nobody yet"]\n', stderr="")
            with mock.patch.object(qa.subprocess, "run", return_value=ok_proc) as run_mock:
                first = qa.ocr_png_texts(png_path, 64, 64, {})
                second = qa.ocr_png_texts(png_path, 64, 64, {})
                self.assertEqual(first, ["Count: 0", "Nobody yet"])
                self.assertEqual(second, ["Count: 0", "Nobody yet"])
                self.assertEqual(run_mock.call_count, 1)

    @unittest.skipUnless(platform.system() == "Darwin", "macOS Vision OCR only")
    def test_vision_ocr_helper_compiles_and_reads_real_png_on_macos(self):
        ocr_bin = qa.ensure_vision_ocr_binary()
        self.assertIsNotNone(ocr_bin)
        self.assertEqual(ocr_bin.name, "leannative-vision-ocr")

        # Render a real PNG containing visible text using pure headless Objective-C (CoreGraphics + CoreText + ImageIO)
        render_src = self.base / "render.m"
        render_bin = self.base / "render"
        render_src.write_text(
            "#import <Foundation/Foundation.h>\n"
            "#import <CoreGraphics/CoreGraphics.h>\n"
            "#import <CoreText/CoreText.h>\n"
            "#import <ImageIO/ImageIO.h>\n"
            "static void drawLine(CGContextRef ctx, NSString *text, CGFloat x, CGFloat y) {\n"
            "    CTFontRef font = CTFontCreateWithName(CFSTR(\"Helvetica-Bold\"), 44.0, NULL);\n"
            "    NSDictionary *attrs = @{(__bridge id)kCTFontAttributeName: (__bridge id)font};\n"
            "    NSAttributedString *as = [[NSAttributedString alloc] initWithString:text attributes:attrs];\n"
            "    CTLineRef line = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)as);\n"
            "    CGContextSetTextPosition(ctx, x, y);\n"
            "    CTLineDraw(line, ctx);\n"
            "    CFRelease(line);\n"
            "    CFRelease(font);\n"
            "}\n"
            "int main(int argc, const char *argv[]) {\n"
            "    @autoreleasepool {\n"
            "        if (argc < 2) return 2;\n"
            "        CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();\n"
            "        CGContextRef ctx = CGBitmapContextCreate(NULL, 640, 240, 8, 0, cs, kCGImageAlphaPremultipliedLast);\n"
            "        CGColorSpaceRelease(cs);\n"
            "        CGContextSetRGBFillColor(ctx, 1, 1, 1, 1);\n"
            "        CGContextFillRect(ctx, CGRectMake(0, 0, 640, 240));\n"
            "        CGContextSetRGBFillColor(ctx, 0, 0, 0, 1);\n"
            "        drawLine(ctx, @\"Count: 0\", 40, 150);\n"
            "        drawLine(ctx, @\"Nobody yet\", 40, 70);\n"
            "        CGImageRef img = CGBitmapContextCreateImage(ctx);\n"
            "        CGContextRelease(ctx);\n"
            "        NSURL *url = [NSURL fileURLWithPath:[NSString stringWithUTF8String:argv[1]]];\n"
            "        CGImageDestinationRef dst = CGImageDestinationCreateWithURL((__bridge CFURLRef)url, CFSTR(\"public.png\"), 1, NULL);\n"
            "        CGImageDestinationAddImage(dst, img, NULL);\n"
            "        BOOL ok = CGImageDestinationFinalize(dst);\n"
            "        CFRelease(dst);\n"
            "        CGImageRelease(img);\n"
            "        return ok ? 0 : 1;\n"
            "    }\n"
            "}\n"
        )
        cp = subprocess.run(
            [
                "clang", "-O2", "-fobjc-arc",
                "-framework", "Foundation", "-framework", "CoreGraphics",
                "-framework", "CoreText", "-framework", "ImageIO",
                str(render_src), "-o", str(render_bin),
            ],
            capture_output=True,
            text=True,
        )
        self.assertEqual(cp.returncode, 0, cp.stderr)

        sim_dir = self.base / "sim-real-ocr"
        (sim_dir / "screenshots").mkdir(parents=True)
        png_path = sim_dir / "screenshots" / "simple-launch.png"
        rp = subprocess.run([str(render_bin), str(png_path)], capture_output=True, text=True)
        self.assertEqual(rp.returncode, 0, rp.stderr)

        journeys = [
            {
                "name": "tour",
                "title": "Real Vision OCR launch screen",
                "story": "Launch shows Count: 0 and Nobody yet.",
                "passed": True,
                "seconds": 0.5,
                "screenshots": ["simple-launch"],
                "steps": [
                    {
                        "title": "Launching starts at Count: 0 with 'Nobody yet'",
                        "startMs": 0,
                        "endMs": 500,
                        "passed": True,
                        "actions": [
                            "launch",
                            'see "Count: 0"',
                            'see "Greeting" is "Nobody yet"',
                            'checkpoint "simple-launch" "The counter reads \'Count: 0\' and the greeting reads \'Nobody yet\'"',
                        ],
                        "checkpoints": [
                            {
                                "name": "simple-launch",
                                "claim": "The counter reads 'Count: 0' and the greeting reads 'Nobody yet'",
                                "atMs": 450,
                                "step": "Launching starts at Count: 0 with 'Nobody yet'",
                            }
                        ],
                    }
                ],
                "checkpoints": [
                    {
                        "name": "simple-launch",
                        "claim": "The counter reads 'Count: 0' and the greeting reads 'Nobody yet'",
                        "atMs": 450,
                        "step": "Launching starts at Count: 0 with 'Nobody yet'",
                    }
                ],
            }
        ]
        (sim_dir / "journeys.json").write_text(json.dumps(journeys, indent=2))

        report = qa.evaluate_bundle(
            sim_dir,
            backend="heuristic",
            require_png=True,
            negative_control=True,
        )
        self.assertTrue(report["passed"])
        self.assertEqual(report["ocr_pngs"], 1)
        self.assertEqual(report["unjudged"], [])
        self.assertTrue(report["negative_control"]["passed"])


class OcrDigitVariantTests(unittest.TestCase):
    """Vision reads a lone 0 as O and confuses O/o/I/l with digits inside numbers: each OCR line is kept as read
    and beside it the reading with those words as digits, so a true number claim passes and a false one still fails."""

    def test_variants_read_number_like_words_as_digits(self):
        self.assertEqual(qa.ocr_digit_variants(["Window spend O of 250"]), ["Window spend 0 of 250"])
        self.assertEqual(qa.ocr_digit_variants(["Sent 1O0 sats", "2l messages"]), ["Sent 100 sats", "21 messages"])

    def test_words_and_numbers_vision_read_right_have_no_variant(self):
        self.assertEqual(qa.ocr_digit_variants(["I agree", "Oil and Olive", "Count: 250", "Hello world"]), [])

    def test_true_number_claim_passes_and_false_one_still_fails(self):
        evidence = ["Window spend O of 250"]
        evidence += qa.ocr_digit_variants(evidence)
        problems, checked, unjudged = qa.claim_support("The vault shows window spend 0 of 250", evidence, "on screen")
        self.assertEqual(problems, [])
        self.assertIsNone(unjudged)
        self.assertGreater(checked, 0)
        problems, _, _ = qa.claim_support("The vault shows window spend 7 of 250", evidence, "on screen")
        self.assertTrue(problems)
        problems, _, _ = qa.claim_support("The vault shows window spend 987654 of 999999", evidence, "on screen")
        self.assertTrue(problems)

    def test_ocr_lines_get_their_variants_but_recorded_text_does_not(self):
        with tempfile.TemporaryDirectory() as tmp:
            png = Path(tmp) / "shot.png"
            png.write_bytes(make_png(80, 80, visible_texts=["Window spend O of 250"]))
            w, h, chunks = qa.png_info(png)
            self.assertEqual(qa.ocr_png_texts(png, w, h, chunks), ["Window spend O of 250"])
            fake_bin = Path(tmp) / "ocr"
            fake_bin.write_text("#!/bin/sh\necho '[\"Window spend O of 250\"]'\n")
            fake_bin.chmod(0o755)
            png.write_bytes(make_png(80, 80))
            w, h, chunks = qa.png_info(png)
            with mock.patch.object(qa, "ensure_vision_ocr_binary", return_value=fake_bin):
                self.assertEqual(
                    qa.ocr_png_texts(png, w, h, chunks), ["Window spend O of 250", "Window spend 0 of 250"])


if __name__ == "__main__":
    unittest.main()
