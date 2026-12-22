"""Unit tests for scripts/downstream.py: what it reports, and what it never prints. No network and no Lean."""
import contextlib
import importlib.util
import io
import json
from pathlib import Path
import tempfile
import unittest
from unittest import mock

SCRIPT = Path(__file__).resolve().parents[1] / "downstream.py"
WORKFLOW = Path(__file__).resolve().parents[3] / ".github" / "workflows" / "downstream.yml"
spec = importlib.util.spec_from_file_location("downstream", SCRIPT)
ds = importlib.util.module_from_spec(spec)
spec.loader.exec_module(ds)

SHA, MAIN, PIN = "a" * 40, "b" * 40, "c" * 40


def cell(consumer="winnow", leg="main", public=True, sha=SHA):
    return {"consumer": consumer, "leg": leg, "runner": "linux", "sha": sha, "main": MAIN, "public": public}


def res(consumer, leg, status):
    steps = [{"cwd": "LeanApp", "command": "lake build", "exit": 1, "seconds": 2.0}] if status == "failed" else []
    return ds.result(cell(consumer, leg), status, leannative=MAIN, steps=steps)


class Reports(unittest.TestCase):
    def test_only_main_failing_beside_a_passing_pin_is_mains_doing(self):
        for pin, main, broken in [("passed", "failed", True), ("failed", "failed", False), ("error", "failed", False),
                                  ("passed", "error", False), ("passed", "passed", False), ("skipped", "skipped", False)]:
            with self.subTest(pin=pin, main=main):
                got = ds.broken_by_main([res("winnow", "pin", pin), res("winnow", "main", main)])
                self.assertEqual([r["consumer"] for r in got], ["winnow"] if broken else [])

    def report(self, open_issues):
        calls = []

        def gh(*args, stdin=None):
            calls.append((args, stdin))
            return json.dumps(open_issues) if args[:2] == ("issue", "list") else "https://example.test/issues/9\n"
        with contextlib.redirect_stdout(io.StringIO()):
            ds.report([res("winnow", "pin", "passed"), res("winnow", "main", "failed"), res("book", "pin", "failed"),
                       res("book", "main", "failed")], "https://example.test/runs/1", gh=gh)
        return calls[1:]

    def test_a_new_break_opens_one_issue(self):
        # a title that only contains this one is another issue
        ((args, body),) = self.report([{"number": 3, "title": "downstream: winnow breaks on main, again"}])
        self.assertEqual(args[:4], ("issue", "create", "--title", "downstream: winnow breaks on main"))
        self.assertIn("https://example.test/runs/1", body)
        self.assertIn(MAIN, body)

    def test_a_known_break_rewrites_its_issue(self):
        ((args, _),) = self.report([{"number": 7, "title": "downstream: winnow breaks on main"}])
        self.assertEqual(args[:3], ("issue", "edit", "7"))

    def test_a_job_that_left_no_result_is_an_error_and_fails_the_run(self):
        with tempfile.TemporaryDirectory() as d:
            cells = [cell(leg="pin"), cell(leg="main")]
            (Path(d) / "winnow-pin.json").write_text(json.dumps(res("winnow", "pin", "passed")))
            self.assertEqual([r["status"] for r in ds.load(cells, Path(d))], ["passed", "error"])
            with contextlib.redirect_stdout(io.StringIO()) as out:
                code = ds.main(["summary", "--plan", json.dumps(cells), "--results", d])
            self.assertEqual(code, 1)
            self.assertIn("| winnow | main | error |", out.getvalue())


class Cells(unittest.TestCase):
    def run_cell(self, c, checks, fetch=lambda *a: PIN):
        with tempfile.TemporaryDirectory() as d, contextlib.redirect_stdout(io.StringIO()) as out:
            work, results = Path(d) / "work", Path(d) / "results"
            (work / "winnow").mkdir(parents=True)
            with mock.patch.object(ds, "fetch", fetch), \
                    mock.patch.dict(ds.CONSUMERS["winnow"], checks=checks), \
                    mock.patch.dict(ds.os.environ, {ds.TOKEN: "hunter2"}):
                r = ds.run_cell(c, work, results)
            self.assertEqual(json.loads((results / f"winnow-{c['leg']}.json").read_text()), r)
            return r, out.getvalue(), {f.name: f.read_text() for f in results.iterdir()}

    def test_a_failure_stops_the_checks_and_the_token_never_reaches_them(self):
        r, out, _ = self.run_cell(cell(), [(".", f"echo \"token=${{{ds.TOKEN}:-none}}\""), (".", "exit 3"), (".", "echo no")])
        self.assertEqual((r["status"], [s["exit"] for s in r["steps"]]), ("failed", [0, 3]))
        self.assertIn("token=none", out)

    def test_a_private_consumers_output_is_not_published(self):
        r, out, files = self.run_cell(cell(public=False), [(".", "echo $((6 * 7))42")])
        self.assertEqual(r["status"], "passed")
        self.assertNotIn("4242", out + "".join(files.values()))

    def test_an_unreadable_consumer_is_skipped_and_a_bad_setup_is_an_error(self):
        r, _, _ = self.run_cell(cell(public=False, sha=""), [])
        self.assertEqual(r["status"], "skipped")
        self.assertIn(ds.TOKEN, r["note"])

        def broken(*_):
            raise ds.Setup("no network")
        r, _, _ = self.run_cell(cell(), [], fetch=broken)
        self.assertEqual((r["status"], r["note"]), ("error", "no network"))

    def test_the_main_leg_overrides_the_manifests_entry_and_edits_nothing(self):
        entry = {"url": ds.LEANNATIVE, "type": "git", "subDir": "framework/lean", "rev": PIN, "name": "leannative",
                 "inputRev": PIN, "configFile": "lakefile.toml"}
        manifest = json.dumps({"packages": [{"type": "path", "name": "winnow"}, entry]})

        def clone(url, sha, to, token=""):
            (to / "LeanApp").mkdir(parents=True)
            (to / "LeanApp" / "lake-manifest.json").write_text(manifest)
        for leg, rev in (("pin", PIN), ("main", MAIN)):
            with self.subTest(leg=leg), tempfile.TemporaryDirectory() as d, mock.patch.object(ds, "clone", clone), \
                    mock.patch.object(ds.subprocess, "run", return_value=mock.Mock(returncode=0)), \
                    mock.patch.object(ds, "leannative_head", return_value=rev):
                self.assertEqual(ds.fetch(cell(leg=leg), Path(d)), rev)
                app = Path(d) / "winnow" / "LeanApp"
                self.assertEqual((app / "lake-manifest.json").read_text(), manifest)
                overrides = app / ".lake" / "package-overrides.json"
                self.assertEqual(overrides.exists(), leg == "main")
                if leg == "main":
                    self.assertEqual(json.loads(overrides.read_text())["packages"], [{**entry, "rev": MAIN, "inputRev": MAIN}])


class Table(unittest.TestCase):
    def test_every_consumer_is_complete_and_named_in_the_workflow(self):
        for name, c in ds.CONSUMERS.items():
            with self.subTest(consumer=name):
                self.assertIn(c["runner"], ("linux", "macos"))
                self.assertTrue(c["checks"])
                self.assertEqual("workspace" in c, "sibling" not in c)
                if "sibling" in c:
                    self.assertRegex(c["known_good"], r"^[0-9a-f]{40}$")
        self.assertIn(f"One consumer ({', '.join(ds.CONSUMERS)}), or all", WORKFLOW.read_text())


if __name__ == "__main__":
    unittest.main()
