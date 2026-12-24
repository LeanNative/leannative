"""Unit tests for scripts/downstream.py: public-only policy, reporting, and cell execution. No network and no Lean."""
import contextlib
import importlib.util
import io
import json
from pathlib import Path
import re
import tempfile
import unittest
from unittest import mock

SCRIPT = Path(__file__).resolve().parents[1] / "downstream.py"
WORKFLOW = Path(__file__).resolve().parents[3] / ".github" / "workflows" / "downstream.yml"
spec = importlib.util.spec_from_file_location("downstream", SCRIPT)
ds = importlib.util.module_from_spec(spec)
spec.loader.exec_module(ds)

SHA, MAIN, PIN = "a" * 40, "b" * 40, "c" * 40


def cell(consumer="winnow", leg="main", sha=SHA, note=""):
    return {"consumer": consumer, "leg": leg, "runner": "linux", "sha": sha, "main": MAIN, "note": note}


def res(consumer, leg, status):
    steps = [{"cwd": "LeanApp", "command": "lake build", "exit": 1, "seconds": 2.0}] if status in ("failed", "known") else []
    return ds.result(cell(consumer, leg), status, leannative=MAIN, steps=steps)


class Reports(unittest.TestCase):
    def test_only_main_failing_beside_a_passing_pin_is_mains_doing(self):
        for pin, main, broken in [("passed", "failed", True), ("passed", "known", True), ("failed", "failed", False), ("error", "failed", False),
                                  ("passed", "error", False), ("passed", "passed", False)]:
            with self.subTest(pin=pin, main=main):
                got = ds.broken_by_main([res("winnow", "pin", pin), res("winnow", "main", main)])
                self.assertEqual([r["consumer"] for r in got], ["winnow"] if broken else [])

    def report(self, open_issues, main="failed"):
        calls = []

        def gh(*args, stdin=None):
            calls.append((args, stdin))
            return json.dumps(open_issues) if args[:2] == ("issue", "list") else "https://example.test/issues/9\n"
        with contextlib.redirect_stdout(io.StringIO()):
            ds.report([res("winnow", "pin", "passed"), res("winnow", "main", main), res("book", "pin", "failed"),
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

    def test_a_break_that_is_over_closes_its_issue_and_an_error_does_not(self):
        known = [{"number": 7, "title": "downstream: winnow breaks on main"}]
        ((args, _),) = self.report(known, main="passed")
        self.assertEqual(args[:3], ("issue", "close", "7"))
        self.assertEqual(self.report(known, main="error"), [])
        self.assertEqual(self.report([], main="passed"), [])

    def test_a_known_break_is_named_and_does_not_fail_the_run(self):
        for status, code in (("known", 0), ("failed", 1)):
            with self.subTest(status=status), tempfile.TemporaryDirectory() as d:
                cells = [cell(leg="pin"), cell(leg="main")]
                for leg, s in (("pin", "passed"), ("main", status)):
                    (Path(d) / f"winnow-{leg}.json").write_text(json.dumps(res("winnow", leg, s)))
                with contextlib.redirect_stdout(io.StringIO()) as out:
                    self.assertEqual(ds.main(["summary", "--plan", json.dumps(cells), "--results", d]), code)
                self.assertIn(f"main breaks: winnow{' (known)' if status == 'known' else ''}.", out.getvalue())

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
    def run_cell(self, c, checks, fetch=lambda *a: PIN, load="true", **more):
        with tempfile.TemporaryDirectory() as d, contextlib.redirect_stdout(io.StringIO()) as out:
            work, results = Path(d) / "work", Path(d) / "results"
            (work / "winnow" / "LeanApp").mkdir(parents=True)
            with mock.patch.object(ds, "fetch", fetch), mock.patch.object(ds, "LOAD", load), \
                    mock.patch.dict(ds.CONSUMERS["winnow"], checks=checks, **more):
                r = ds.run_cell(c, work, results)
            self.assertEqual(json.loads((results / f"winnow-{c['leg']}.json").read_text()), r)
            return r, out.getvalue(), {f.name: f.read_text() for f in results.iterdir()}

    def test_a_failure_stops_the_checks(self):
        r, out, _ = self.run_cell(cell(), [(".", "echo first"), (".", "exit 3"), (".", "echo skipped-after-fail")])
        self.assertEqual((r["status"], [s["exit"] for s in r["steps"]]), ("failed", [0, 0, 3]))
        self.assertIn("first", out)
        self.assertNotIn("skipped-after-fail", out)

    def test_packages_that_do_not_load_are_a_failure(self):
        r, _, _ = self.run_cell(cell(), [(".", "echo no")], load="exit 1")
        self.assertEqual((r["status"], [s["command"] for s in r["steps"]]), ("failed", ["exit 1"]))

    def test_only_the_known_command_on_the_main_leg_is_a_known_break(self):
        known = ("test -e b", "why")
        for leg, first, status in (("main", "true", "known"), ("pin", "true", "failed"), ("main", "false", "failed")):
            with self.subTest(leg=leg, first=first):
                r, _, _ = self.run_cell(cell(leg=leg), [(".", first), (".", known[0])], known=known)
                self.assertEqual((r["status"], r["note"]), (status, "why" if status == "known" else ""))
        r, _, _ = self.run_cell(cell(), [(".", "true")], known=known)
        self.assertEqual(r["status"], "passed")
        self.assertIn("remove its `known`", r["note"])

    def test_a_bad_setup_is_an_error(self):
        r, _, _ = self.run_cell(cell(sha="", note="not found"), [])
        self.assertEqual((r["status"], r["note"]), ("error", "not found"))

        r, _, _ = self.run_cell(cell(sha="", note=""), [])
        self.assertEqual((r["status"], r["note"]), ("error", "no commit planned"))

        def broken(*_):
            raise ds.Setup("no network")
        r, _, _ = self.run_cell(cell(), [], fetch=broken)
        self.assertEqual((r["status"], r["note"]), ("error", "no network"))

    def test_the_main_leg_overrides_the_manifests_entry_and_edits_nothing(self):
        entry = {"url": ds.LEANNATIVE, "type": "git", "subDir": "framework/lean", "rev": PIN, "name": "leannative",
                 "inputRev": PIN, "configFile": "lakefile.toml"}
        manifest = json.dumps({"packages": [{"type": "path", "name": "winnow"}, entry]})

        def clone(url, sha, to):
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


    def test_what_does_not_download_is_an_error_and_what_does_not_load_is_not(self):
        # with a checkout beside it, LeanNative is there before the toolchain is
        for consumer in ("winnow", "deskpilot"):
            for fails, there, setup in (("--version", True, True), ("env", False, True), ("env", True, False)):
                with self.subTest(consumer=consumer, fails=fails, there=there), tempfile.TemporaryDirectory() as d:
                    def run(command, **_):
                        return mock.Mock(returncode=int(command[1] == fails), stdout="", stderr="oh no")
                    with mock.patch.object(ds, "clone"), mock.patch.object(ds.subprocess, "run", run), \
                            mock.patch.object(ds, "manifest_entry", return_value={"rev": PIN}), \
                            mock.patch.object(ds, "leannative_head", return_value=MAIN if there else ""):
                        (Path(d) / consumer / "LeanApp").mkdir(parents=True)
                        if setup:
                            with self.assertRaisesRegex(ds.Setup, "oh no"):
                                ds.fetch(cell(consumer), Path(d))
                        else:
                            self.assertEqual(ds.fetch(cell(consumer), Path(d)), MAIN)


class Plan(unittest.TestCase):
    def plan(self, **extra):
        """The cells while the book cannot be read."""
        def ls_remote(url, ref):
            if url == ds.url_of("book"):
                raise ds.Setup("not found")
            return MAIN if url == ds.LEANNATIVE else SHA
        with mock.patch.object(ds, "ls_remote", ls_remote), mock.patch.dict(ds.CONSUMERS["winnow"], **extra):
            return {c["consumer"]: c for c in ds.plan("all", ("main",))}

    def test_a_consumer_that_cannot_be_read_is_its_own_error_and_the_rest_still_run(self):
        cells = self.plan()
        self.assertEqual({n: (c["sha"], c["note"]) for n, c in cells.items()},
                         {n: ("", "not found") if n == "book" else (SHA, "") for n in ds.CONSUMERS})

    def test_private_consumer_is_rejected(self):
        with self.assertRaisesRegex(SystemExit, "public repositories only"):
            self.plan(private=True)

    def test_git_env_uses_no_credentials(self):
        env = ds.git_env()
        self.assertEqual(env["GIT_TERMINAL_PROMPT"], "0")
        self.assertEqual(env["GIT_CONFIG_COUNT"], "1")
        self.assertEqual(env["GIT_CONFIG_KEY_0"], "credential.helper")
        self.assertEqual(env["GIT_CONFIG_VALUE_0"], "")
        self.assertNotIn("GIT_CONFIG_KEY_1", env)

    def test_git_is_tried_again_before_it_is_an_error(self):
        down, up = mock.Mock(returncode=128, stderr="reset by peer"), mock.Mock(returncode=0, stdout=f"{SHA}\tHEAD\n")
        for answers, ok in (([down, down, up], True), ([down] * 3, False)):
            with self.subTest(ok=ok), mock.patch.object(ds.time, "sleep"), \
                    mock.patch.object(ds.subprocess, "run", side_effect=answers):
                if ok:
                    self.assertEqual(ds.ls_remote("url", "HEAD"), SHA)
                else:
                    self.assertRaisesRegex(ds.Setup, "reset by peer", ds.ls_remote, "url", "HEAD")


class Table(unittest.TestCase):
    def test_every_consumer_is_complete_and_named_in_the_workflow(self):
        for name, c in ds.CONSUMERS.items():
            with self.subTest(consumer=name):
                self.assertIn(c["runner"], ("linux", "macos"))
                self.assertNotIn("private", c)
                self.assertTrue(c["checks"])
                self.assertEqual("workspace" in c, "sibling" not in c)
                if "known" in c:
                    self.assertEqual(c["known"][0], c["checks"][-1][1])
                if "sibling" in c:
                    self.assertRegex(c["known_good"], r"^[0-9a-f]{40}$")
        self.assertIn(f"One consumer ({', '.join(ds.CONSUMERS)}), or all", WORKFLOW.read_text())

    def test_workflow_uses_only_public_hosted_runners_and_no_secrets(self):
        non_comment = "\n".join(
            line.split("#", 1)[0] for line in WORKFLOW.read_text().splitlines()
        )
        for forbidden in ("MACOS_RUNNER", "self-hosted", "laptop", "DOWNSTREAM_READ_TOKEN", "secrets."):
            self.assertNotIn(forbidden, non_comment)
        runs_on_lines = re.findall(r"^\s*runs-on:\s*(.+)$", non_comment, re.MULTILINE)
        self.assertTrue(runs_on_lines)
        for line in runs_on_lines:
            self.assertRegex(line.strip(), r"^(ubuntu-latest|\$\{\{\s*matrix\.cell\.runner == 'linux' && 'ubuntu-latest' \|\| 'macos-15'\s*\}\})$")


if __name__ == "__main__":
    unittest.main()
