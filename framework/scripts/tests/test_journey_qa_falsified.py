"""journey-qa with the heuristic backend must not pass falsified evidence (`make check`: unittest discover).

A passing headless bundle with three distinct screens is falsified one way at a time: (a) a quoted value changed,
(b) a number changed, (c) approval and refusal flipped, (d) a claim replaced by a fluent false sentence with
nothing in it to check, (e) two checkpoints' claims swapped, (f) a step's actions emptied. (a), (b), (c), (e) and
(f) must be rejected by the text rules; (d) must be reported NOT JUDGED and fail unless --allow-unjudged.
"""
import contextlib
import copy
import importlib.machinery
import importlib.util
import io
import json
from pathlib import Path
import tempfile
import unittest

QA_SCRIPT = Path(__file__).resolve().parents[2] / "native" / "ci" / "journey-qa"
loader = importlib.machinery.SourceFileLoader("journey_qa_falsified", str(QA_SCRIPT))
spec = importlib.util.spec_from_loader(loader.name, loader)
qa = importlib.util.module_from_spec(spec)
loader.exec_module(qa)

# A PNG with no text in it and none embedded
BLANK_PNG = bytes.fromhex(
    "89504e470d0a1a0a0000000d4948445200000001000000010802000000907753de"
    "0000000c4944415478da6360606000000004000163c5e0b00000000049454e44ae426082"
)

# Three distinct screens: two as examples/simple's headless run records them, and a ledger with both outcomes on it
LAUNCH = ["Simple", "Counter", "Count: 0", "−1", "+1", "Greeting", "Name", "Who is here", "Nobody yet", "Notes", "0 notes"]
COUNTER = ["Simple", "Counter", "Count: 2", "−1", "+1", "Greeting", "Name", "Ada", "Hello, Ada", "Notes", "0 notes"]
NOTES = [
    "Simple", "Counter", "Count: 2", "−1", "+1", "Greeting", "Name", "Ada", "Hello, Ada", "Notes", "2 notes",
    "Buy milk", "Prove it in Lean",
]
LEDGER = [
    "Vouch", "Ledger", "Approved 90 sats to bc1q-bob", "Refused 500 sats to bc1q-mallory",
    "Window spend", "90 of 250", "Count: 2",
]


class FalsifiedEvidenceTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.base = Path(tmp.name)
        self.bundle = self.base / "wire-out"
        (self.bundle / "screenshots").mkdir(parents=True)
        self.report_path = self.base / "report.json"
        specs = [
            (
                "Launching starts at 'Count: 0' with 'Nobody yet' as the greeting",
                ["launch", 'see "Count: 0"', 'see "Greeting" is "Nobody yet"'],
                "launch", "The counter reads 'Count: 0' and the greeting reads 'Nobody yet'", LAUNCH,
            ),
            (
                "Tapping '+1' and typing 'Ada' greets her with 'Hello, Ada'",
                ['click "+1" (2×)', 'see "Count: 2"', 'enter "Ada" into "Name"', 'see "Greeting" is "Hello, Ada"'],
                "counter", "The counter reads 'Count: 2' and the greeting reads 'Hello, Ada'", COUNTER,
            ),
            (
                "The ledger lists what was Approved 90 sats to bc1q-bob",
                ['click "Ledger"', 'see "Approved 90 sats to bc1q-bob"', 'see "Window spend" is "90 of 250"'],
                "ledger", "Approved 90 sats to bc1q-bob, and the window spend reads '90 of 250'", LEDGER,
            ),
        ]
        steps, checkpoints = [], []
        for i, (title, actions, name, claim, texts) in enumerate(specs):
            tree = {"t": "screen", "title": texts[0], "c": [{"t": "text", "s": s} for s in texts[1:]]}
            (self.bundle / "screenshots" / f"{name}.wire.json").write_text(json.dumps(tree))
            cp = {"name": name, "claim": claim, "atMs": i * 100 + 90, "step": title, "visibleTexts": texts}
            checkpoints.append(cp)
            steps.append({
                "title": title, "startMs": i * 100, "endMs": i * 100 + 99, "passed": True,
                "actions": actions + [f"checkpoint {json.dumps(name)} {json.dumps(claim)}"],
                "checkpoints": [copy.deepcopy(cp)],
            })
        self.journeys = [{
            "name": "tour", "title": "Counting, greeting, and the ledger", "story": "A person counts and is greeted.",
            "passed": True, "seconds": 0.3, "screenshots": [s[2] for s in specs],
            "steps": steps, "checkpoints": checkpoints,
        }]

    # --- helpers: a falsification rewrites the claim wherever journeys.json records it

    def set_claim(self, name, claim):
        j = self.journeys[0]
        for st in j["steps"]:
            for cp in st["checkpoints"]:
                if cp["name"] == name:
                    cp["claim"] = claim
                    st["actions"] = [a for a in st["actions"] if not a.startswith("checkpoint ")]
                    st["actions"].append(f"checkpoint {json.dumps(name)} {json.dumps(claim)}")
        for cp in j["checkpoints"]:
            if cp["name"] == name:
                cp["claim"] = claim

    def set_screen(self, name, texts):
        tree = {"t": "screen", "title": texts[0], "c": [{"t": "text", "s": s} for s in texts[1:]]}
        (self.bundle / "screenshots" / f"{name}.wire.json").write_text(json.dumps(tree))
        for cp in self.journeys[0]["checkpoints"] + [c for st in self.journeys[0]["steps"] for c in st["checkpoints"]]:
            if cp["name"] == name:
                cp["visibleTexts"] = texts

    def claim(self, name):
        return next(cp["claim"] for cp in self.journeys[0]["checkpoints"] if cp["name"] == name)

    def set_step_title(self, index, title):
        st = self.journeys[0]["steps"][index]
        for cp in self.journeys[0]["checkpoints"] + st["checkpoints"]:
            if cp["step"] == st["title"]:
                cp["step"] = title
        st["title"] = title

    def run_qa(self, *extra):
        (self.bundle / "journeys.json").write_text(json.dumps(self.journeys, indent=2))
        self.report_path.unlink(missing_ok=True)
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            rc = qa.main([str(self.bundle), "--backend", "heuristic", "--report", str(self.report_path), *extra])
        report = json.loads(self.report_path.read_text()) if self.report_path.exists() else None
        return rc, out.getvalue(), err.getvalue(), report

    def assert_rejected(self, *needles):
        """Refuted by the text rules: fails, not for want of a judge, and with --allow-unjudged too."""
        rc, out, err, _ = self.run_qa()
        self.assertNotEqual(rc, 0, f"a falsified bundle passed: {out}")
        self.assertNotIn("passed", out)
        self.assertIn("journey-qa: FAILED", err)
        self.assertNotIn("NOT JUDGED", err)
        for needle in needles:
            self.assertIn(needle, err)
        self.assertNotEqual(self.run_qa("--allow-unjudged")[0], 0)

    # --- the bundle as recorded

    def test_the_unfalsified_bundle_passes_and_says_what_was_not_judged(self):
        rc, out, err, report = self.run_qa()
        self.assertEqual(rc, 0, err)
        self.assertIn("backend=heuristic", out)
        self.assertIn("the screenshots and video were NOT judged", out)
        self.assertTrue(report["passed"])
        self.assertEqual(report["backend"], "heuristic")
        self.assertEqual(report["judged_by"], "heuristic")
        self.assertIn("NOT judged", report["judgement"])
        self.assertIs(report["images_judged"], False)
        self.assertIs(report["video_judged"], False)
        self.assertEqual(report["unjudged"], [])
        self.assertEqual(report["claims_supported_by_text_rules"], 6)
        variants = {v["variant"]: v for v in report["negative_control"]["variants_tested"]}
        self.assertEqual(set(variants), {"counterfactual-claim", "hollow-step-actions", "unsupported-fluent-claim"})
        self.assertTrue(variants["counterfactual-claim"]["rejected"])
        self.assertTrue(variants["hollow-step-actions"]["rejected"])
        self.assertFalse(variants["unsupported-fluent-claim"]["rejected"])
        self.assertIn("not judged", variants["unsupported-fluent-claim"]["outcome"])

    # --- (a) a quoted value changed to one that is not on screen

    def test_a_checkpoint_quoted_value_not_on_screen_is_rejected(self):
        self.set_claim("counter", "The counter reads 'Count: 2' and the greeting reads 'Hello, Bob'")
        self.assert_rejected("'Hello, Bob'", "checkpoint 'counter'")

    def test_a_checkpoint_quoted_value_from_another_screen_is_rejected(self):
        # 'Nobody yet' is in the bundle (the launch screen, and the first step's trace) but not on this screen
        self.set_claim("counter", "The counter reads 'Count: 2' and the greeting reads 'Nobody yet'")
        self.assert_rejected("'Nobody yet'", "checkpoint 'counter'")

    def test_a_step_quoted_value_not_in_its_actions_is_rejected(self):
        self.set_step_title(1, "Tapping '+1' and typing 'Bob' greets her with 'Hello, Ada'")
        self.assert_rejected("'Bob'", "in the step's recorded actions")

    def test_a_quoted_value_that_is_part_of_a_longer_number_is_rejected(self):
        self.set_claim("ledger", "The window spend reads '90 of 25'")
        self.assert_rejected("'90 of 25'")

    # --- (b) a number changed

    def test_a_changed_number_absent_from_the_screen_is_rejected(self):
        self.set_claim("ledger", "Approved 70 sats to bc1q-bob, and the window spend reads '90 of 250'")
        self.assert_rejected("claimed number '70'")

    def test_a_changed_number_that_is_elsewhere_on_the_screen_is_rejected(self):
        # 500 is on the ledger, in Mallory's refusal
        self.set_claim("ledger", "Approved 500 sats to bc1q-bob, and the window spend reads '90 of 250'")
        self.assert_rejected("approved 500 sats to bc1q-bob")

    def test_changed_numbers_that_swap_places_are_rejected(self):
        self.set_claim("ledger", "The window spend reads 250 of 90")
        self.assert_rejected("250 of 90")

    def test_a_changed_number_beside_the_wrong_word_is_rejected(self):
        # 0 is on the counter screen, as "0 notes"
        self.set_claim("counter", "Counter at Count: 0 and the greeting reads 'Hello, Ada'")
        self.assert_rejected("claimed number '0'", "'count 0'")

    def test_a_changed_number_in_a_step_claim_is_rejected(self):
        self.set_step_title(2, "The ledger lists what was Approved 250 sats to bc1q-bob")
        self.assert_rejected("in the step's recorded actions")

    # --- (c) approval and refusal flipped

    def test_flipped_polarity_is_rejected_when_the_screen_has_both_outcomes(self):
        self.set_claim("ledger", "Refused 90 sats to bc1q-bob, and the window spend reads '90 of 250'")
        self.assert_rejected("refused 90 sats to bc1q-bob")

    def test_the_issue_113_falsehood_is_rejected(self):
        self.set_claim("ledger", "Approved 500 sats to bc1q-mallory")
        self.assert_rejected("approved 500 sats to bc1q-mallory")

    def test_flipped_polarity_in_quotes_is_rejected(self):
        self.set_claim("ledger", "The ledger reads 'Refused 90 sats to bc1q-bob'")
        self.assert_rejected("'Refused 90 sats to bc1q-bob'")

    def test_a_swapped_recipient_is_rejected(self):
        self.set_claim("ledger", "Approved 90 sats to bc1q-mallory")
        self.assert_rejected("approved 90 sats to bc1q-mallory")

    def test_an_outcome_word_alone_is_rejected_when_the_screen_shows_the_opposite(self):
        self.set_screen("ledger", ["Vouch", "Refused 500 sats to bc1q-mallory"])
        self.set_claim("ledger", "The spend was approved by the vault")
        self.assert_rejected("asserts approval")

    def test_flipped_polarity_in_a_step_claim_is_rejected(self):
        self.set_step_title(2, "The ledger lists what was Refused 90 sats to bc1q-bob")
        self.assert_rejected("asserts refusal/failure", "in the step's recorded actions")

    # --- (d) a fluent false sentence with nothing in it to check

    def test_a_fluent_false_claim_is_not_judged_and_fails(self):
        self.set_claim("counter", "The greeting shows nobody yet")
        rc, out, err, report = self.run_qa()
        self.assertNotEqual(rc, 0, f"an unjudged claim passed: {out}")
        self.assertNotIn("passed", out)
        self.assertIn("NOT JUDGED", err)
        self.assertIn("checkpoint 'counter'", err)
        self.assertIn("'The greeting shows nobody yet'", err)
        self.assertIn("quoting the on-screen text", err)
        self.assertIn("configure a model backend", err)
        self.assertFalse(report["passed"])
        self.assertEqual([(u["kind"], u["name"]) for u in report["unjudged"]], [("checkpoint", "counter")])

    def test_a_fluent_false_step_claim_is_not_judged_and_fails(self):
        self.set_step_title(1, "Somebody else typed a different name here")
        rc, _, err, _ = self.run_qa()
        self.assertNotEqual(rc, 0)
        self.assertIn("NOT JUDGED", err)
        self.assertIn("'Somebody else typed a different name here'", err)

    def test_a_negated_claim_is_not_judged_even_though_it_quotes_screen_text(self):
        self.set_claim("counter", "The greeting does not read 'Hello, Ada'")
        rc, _, err, _ = self.run_qa()
        self.assertNotEqual(rc, 0)
        self.assertIn("NOT JUDGED", err)
        self.assertIn("negation", err)

    def test_allow_unjudged_passes_with_a_warning_and_records_the_claim(self):
        self.set_claim("counter", "The greeting shows nobody yet")
        rc, out, err, report = self.run_qa("--allow-unjudged")
        self.assertEqual(rc, 0, err)
        self.assertIn("WARNING", err)
        self.assertIn("'The greeting shows nobody yet'", err)
        self.assertIn("1 claim(s) NOT JUDGED", out)
        self.assertTrue(report["passed"])
        self.assertEqual(report["judged_by"], "heuristic")
        self.assertTrue(report["allow_unjudged"])
        self.assertEqual(len(report["unjudged"]), 1)
        self.assertEqual(report["unjudged"][0]["claim"], "The greeting shows nobody yet")
        self.assertEqual(report["unjudged"][0]["name"], "counter")

    def test_a_checkpoint_with_no_readable_text_is_not_judged(self):
        # a PNG and no text read from it: the DSL trace does not stand in for the screen
        (self.bundle / "screenshots" / "counter.wire.json").unlink()
        (self.bundle / "screenshots" / "counter.png").write_bytes(BLANK_PNG)
        for cp in self.journeys[0]["checkpoints"] + self.journeys[0]["steps"][1]["checkpoints"]:
            if cp["name"] == "counter":
                del cp["visibleTexts"]
        rc, _, err, report = self.run_qa()
        self.assertNotEqual(rc, 0)
        self.assertIn("NOT JUDGED", err)
        self.assertIn("no text was recorded on screen", err)
        self.assertEqual([u["name"] for u in report["unjudged"]], ["counter"])

    def test_a_journey_with_no_claims_is_not_judged(self):
        self.journeys.append({"name": "legacy", "passed": True, "screenshots": [], "seconds": 0.1})
        rc, _, err, _ = self.run_qa()
        self.assertNotEqual(rc, 0)
        self.assertIn("NOT JUDGED", err)
        self.assertIn("journey 'legacy'", err)

    # --- (e) two checkpoints' claims swapped across distinct screens

    def test_swapped_checkpoint_claims_are_rejected(self):
        for a, b in (("launch", "counter"), ("counter", "ledger"), ("launch", "ledger")):
            with self.subTest(swapped=(a, b)):
                saved = copy.deepcopy(self.journeys)
                claim_a, claim_b = self.claim(a), self.claim(b)
                self.set_claim(a, claim_b)
                self.set_claim(b, claim_a)
                self.assert_rejected(f"checkpoint '{a}'", f"checkpoint '{b}'")
                self.journeys = saved

    def test_swapped_unquoted_claims_are_rejected(self):
        # as examples/simple once wrote them: no quotes, and 0 is on the counter screen too ("0 notes")
        self.set_claim("launch", "Counter at Count: 2 and Greeting showing Hello, Ada")
        self.set_claim("counter", "Simple at launch showing Count: 0 and Nobody yet")
        self.assert_rejected("checkpoint 'launch'", "checkpoint 'counter'")

    def test_swapped_claims_are_rejected_when_only_one_of_them_becomes_false(self):
        # examples/simple's counter and notes screens, with the claims as it first wrote them. The counter's claim
        # is true of both screens; the notes' claim is false of the counter screen, where 2 is only "Count: 2".
        self.set_screen("ledger", NOTES)
        counter_claim = "Counter at Count: 2 and Greeting showing Hello, Ada"
        notes_claim = "Notes list showing 2 notes, Buy milk, and Prove it in Lean"
        self.set_claim("counter", counter_claim)
        self.set_claim("ledger", notes_claim)
        self.assertEqual(self.run_qa()[0], 0)
        self.set_claim("counter", notes_claim)
        self.set_claim("ledger", counter_claim)
        self.assert_rejected("checkpoint 'counter'", "claimed number '2'")

    def test_a_claim_that_differs_between_the_step_and_the_journey_is_rejected(self):
        self.journeys[0]["steps"][1]["checkpoints"][0]["claim"] = "The greeting reads 'Hello, Ada' in red"
        self.assert_rejected("two different claims")

    # --- (f) a step whose actions are emptied

    def test_a_step_with_its_actions_emptied_is_rejected(self):
        self.journeys[0]["steps"][1]["actions"] = []
        self.assert_rejected("zero DSL actions")

    def test_a_step_left_with_only_its_checkpoint_action_is_not_judged(self):
        st = self.journeys[0]["steps"][1]
        st["actions"] = [a for a in st["actions"] if a.startswith("checkpoint ")]
        rc, _, err, _ = self.run_qa()
        self.assertNotEqual(rc, 0)
        self.assertIn("no text was recorded in the step's recorded actions", err)

    # --- the negative control itself

    def test_negative_control_fails_if_the_fluent_false_claim_comes_back_supported(self):
        original = qa.claim_support
        self.addCleanup(setattr, qa, "claim_support", original)

        # a checker that calls supported whatever it did not refute, as the tool did before
        def lenient(claim, evidence, where):
            problems, checked, _ = original(claim, evidence, where)
            return problems, checked, None

        qa.claim_support = lenient
        rc, out, err, report = self.run_qa()
        self.assertNotEqual(rc, 0, out)
        self.assertIn("negative control FAILED (unsupported-fluent-claim)", err)
        self.assertIs(report["negative_control"]["passed"], False)

    def test_the_fluent_false_claim_is_false_of_the_screen_and_has_nothing_to_check(self):
        claim = qa.fluent_false_claim(COUNTER)
        self.assertEqual(claim, "The word simple is nowhere on this screen")
        self.assertEqual(qa.claim_support(claim, COUNTER, "on screen")[:2], ([], 0))
        self.assertTrue(qa.claim_support(claim, COUNTER, "on screen")[2])


if __name__ == "__main__":
    unittest.main()
