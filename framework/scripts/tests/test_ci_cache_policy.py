"""Tests enforcing CI cache write-denial policy across GitHub Actions workflows (#162).

Policy:
1. No workflow may use the combined `actions/cache@…` action (which implicitly saves on
   `pull_request` events in its post-step). Only `actions/cache/restore@…` and explicitly
   gated `actions/cache/save@…` are allowed.
2. Every `actions/cache/save@…` step in `.github/workflows/{check,ios-app,ios-release,downstream}.yml`
   must have an `if:` guard (at step or job level) that evaluates to False on `pull_request`
   and `pull_request_target` events.
3. In `check.yml`, `actions/cache/save@…` must also never write on `workflow_dispatch` or
   non-`main` branches so manual dispatches cannot pollute `main`'s cache.
"""
import re
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[3]
WORKFLOWS_DIR = REPO_ROOT / ".github" / "workflows"
CHECKED_WORKFLOWS = ("check.yml", "ios-app.yml", "ios-release.yml", "downstream.yml")


def _strip_comment(line: str) -> str:
    in_single = False
    in_double = False
    for idx, ch in enumerate(line):
        if ch == "'" and not in_double:
            in_single = not in_single
        elif ch == '"' and not in_single:
            in_double = not in_double
        elif ch == "#" and not in_single and not in_double:
            return line[:idx]
    return line


def _unquote(val: str) -> str:
    val = val.strip()
    if len(val) >= 2 and val[0] == val[-1] and val[0] in ("'", '"'):
        return val[1:-1]
    return val


def parse_workflow_cache_steps(text: str):
    """Extract jobs and any step whose `uses:` references `actions/cache`."""
    results = []
    in_jobs = False
    cur_job = None
    cur_job_indent = None
    cur_job_if = None
    in_steps = False
    steps_indent = None
    cur_step = None
    cur_step_indent = None

    def flush_step():
        nonlocal cur_step
        if cur_step and cur_step.get("uses", "").startswith("actions/cache"):
            results.append(
                {
                    "job": cur_job,
                    "job_if": cur_job_if,
                    "name": cur_step.get("name", "<unnamed>"),
                    "uses": cur_step["uses"],
                    "step_if": cur_step.get("if"),
                }
            )
        cur_step = None

    for raw in text.splitlines():
        clean = _strip_comment(raw).rstrip()
        if not clean.strip():
            continue
        indent = len(clean) - len(clean.lstrip(" "))
        stripped = clean.lstrip(" ")

        if indent == 0:
            flush_step()
            in_jobs = stripped == "jobs:"
            cur_job = None
            cur_job_if = None
            in_steps = False
            continue

        if not in_jobs:
            continue

        if cur_job_indent is None or indent <= cur_job_indent:
            if stripped.endswith(":") and not stripped.startswith("-"):
                flush_step()
                cur_job = stripped[:-1].strip()
                cur_job_indent = indent
                cur_job_if = None
                in_steps = False
                steps_indent = None
                continue

        if cur_job is None:
            continue

        if not in_steps:
            if stripped.startswith("if:"):
                cur_job_if = _unquote(stripped[3:])
            elif stripped == "steps:":
                in_steps = True
                steps_indent = indent
            continue

        if indent <= steps_indent:
            flush_step()
            in_steps = False
            if stripped.startswith("if:"):
                cur_job_if = _unquote(stripped[3:])
            continue

        if stripped.startswith("- "):
            flush_step()
            cur_step_indent = indent
            cur_step = {}
            rest = stripped[2:].strip()
            if ":" in rest:
                k, v = rest.split(":", 1)
                cur_step[k.strip()] = _unquote(v)
        elif cur_step is not None and indent > cur_step_indent:
            if ":" in stripped and not stripped.startswith("-"):
                k, v = stripped.split(":", 1)
                k = k.strip()
                if k in ("name", "uses", "if"):
                    cur_step[k] = _unquote(v)

    flush_step()
    return results


def eval_event_condition(expr: str, event_name: str, ref: str = "refs/heads/main") -> bool:
    """Conservatively evaluate a GitHub Actions `if:` expression for event/ref gating.

    Unknown clauses (such as `steps.cache.outputs.cache-hit != 'true'`) are treated as True
    so that a cache-save step is considered DENIED only when the event/ref logic itself
    proves it cannot run.
    """
    if not expr:
        return True
    s = expr.strip()
    if s.startswith("${{") and s.endswith("}}"):
        s = s[3:-2].strip()

    def eval_atom(atom: str) -> bool:
        a = atom.strip()
        while a.startswith("(") and a.endswith(")"):
            # Strip balanced outer parens only
            depth = 0
            balanced = True
            for i, c in enumerate(a):
                if c == "(":
                    depth += 1
                elif c == ")":
                    depth -= 1
                    if depth == 0 and i != len(a) - 1:
                        balanced = False
                        break
            if balanced and depth == 0:
                a = a[1:-1].strip()
            else:
                break

        # Split top-level || then &&
        for op in ("||", "&&"):
            parts = []
            depth = 0
            in_q = False
            start = 0
            i = 0
            while i < len(a):
                c = a[i]
                if c == "'":
                    in_q = not in_q
                elif not in_q:
                    if c == "(":
                        depth += 1
                    elif c == ")":
                        depth -= 1
                    elif depth == 0 and a[i : i + 2] == op:
                        parts.append(a[start:i])
                        start = i + 2
                        i += 2
                        continue
                i += 1
            if parts:
                parts.append(a[start:])
                if op == "||":
                    return any(eval_atom(p) for p in parts)
                return all(eval_atom(p) for p in parts)

        m = re.fullmatch(r"github\.event_name\s*(==|!=)\s*'([^']+)'", a)
        if m:
            op, val = m.group(1), m.group(2)
            return (event_name == val) if op == "==" else (event_name != val)

        m = re.fullmatch(r"github\.ref\s*(==|!=)\s*'([^']+)'", a)
        if m:
            op, val = m.group(1), m.group(2)
            return (ref == val) if op == "==" else (ref != val)

        return True

    return eval_atom(s)


def audit_workflow(text: str, *, deny_workflow_dispatch: bool = False):
    """Return a list of policy violations for a workflow YAML string."""
    violations = []
    for st in parse_workflow_cache_steps(text):
        uses = st["uses"]
        loc = f"job={st['job']} step={st['name']!r}"
        if uses.startswith("actions/cache@"):
            violations.append(
                f"{loc}: uses combined `{uses}` (implicitly writes cache on pull_request); "
                "split into actions/cache/restore + guarded actions/cache/save"
            )
            continue
        if uses.startswith("actions/cache/restore@"):
            continue
        if uses.startswith("actions/cache/save@"):
            for ev in ("pull_request", "pull_request_target"):
                job_runs = eval_event_condition(st["job_if"], ev, "refs/pull/1/merge")
                step_runs = eval_event_condition(st["step_if"], ev, "refs/pull/1/merge")
                if job_runs and step_runs:
                    violations.append(
                        f"{loc}: actions/cache/save can run on `{ev}` "
                        f"(job_if={st['job_if']!r}, step_if={st['step_if']!r})"
                    )
            if deny_workflow_dispatch:
                for ref in ("refs/heads/main", "refs/heads/feature"):
                    job_runs = eval_event_condition(st["job_if"], "workflow_dispatch", ref)
                    step_runs = eval_event_condition(st["step_if"], "workflow_dispatch", ref)
                    if job_runs and step_runs:
                        violations.append(
                            f"{loc}: actions/cache/save can run on `workflow_dispatch` ({ref}) "
                            f"(job_if={st['job_if']!r}, step_if={st['step_if']!r})"
                        )
                # Also verify pushes/schedules to non-main branches cannot save
                for ev in ("push", "schedule"):
                    job_runs = eval_event_condition(st["job_if"], ev, "refs/heads/feature")
                    step_runs = eval_event_condition(st["step_if"], ev, "refs/heads/feature")
                    if job_runs and step_runs:
                        violations.append(
                            f"{loc}: actions/cache/save can run on `{ev}` for non-main ref "
                            f"(job_if={st['job_if']!r}, step_if={st['step_if']!r})"
                        )
    return violations


class CICachePolicyTests(unittest.TestCase):
    def test_all_workflows_exist(self):
        for name in CHECKED_WORKFLOWS:
            self.assertTrue((WORKFLOWS_DIR / name).is_file(), f"missing workflow {name}")

    def test_no_pr_cache_writes_in_repo_workflows(self):
        for name in CHECKED_WORKFLOWS:
            text = (WORKFLOWS_DIR / name).read_text(encoding="utf-8")
            violations = audit_workflow(text, deny_workflow_dispatch=(name == "check.yml"))
            self.assertEqual(violations, [], f"{name} violated CI cache policy:\n" + "\n".join(violations))

    def test_check_yml_has_expected_save_steps_guarded(self):
        text = (WORKFLOWS_DIR / "check.yml").read_text(encoding="utf-8")
        steps = parse_workflow_cache_steps(text)
        saves = [s for s in steps if s["uses"].startswith("actions/cache/save@")]
        jobs_with_save = {s["job"] for s in saves}
        self.assertEqual(jobs_with_save, {"old-stack", "ln-headless", "ui-catalyst"})
        for s in saves:
            self.assertFalse(
                eval_event_condition(s["job_if"], "pull_request", "refs/pull/42/merge")
                and eval_event_condition(s["step_if"], "pull_request", "refs/pull/42/merge"),
                f"save step in {s['job']} allowed on pull_request",
            )
            self.assertFalse(
                eval_event_condition(s["job_if"], "workflow_dispatch", "refs/heads/feature")
                and eval_event_condition(s["step_if"], "workflow_dispatch", "refs/heads/feature"),
                f"save step in {s['job']} allowed on workflow_dispatch",
            )

    def test_detects_combined_actions_cache_violation(self):
        bad = """
jobs:
  build:
    runs-on: ubuntu-latest
    steps:
      - name: Bad cache
        uses: actions/cache@55cc8345863c7cc4c66a329aec7e433d2d1c52a9
"""
        violations = audit_workflow(bad)
        self.assertEqual(len(violations), 1)
        self.assertIn("combined", violations[0])

    def test_detects_unguarded_cache_save_on_pr(self):
        bad = """
jobs:
  build:
    runs-on: ubuntu-latest
    steps:
      - name: Unguarded save
        if: steps.cache.outputs.cache-hit != 'true'
        uses: actions/cache/save@55cc8345863c7cc4c66a329aec7e433d2d1c52a9
"""
        violations = audit_workflow(bad)
        self.assertTrue(any("pull_request" in v for v in violations), violations)

    def test_detects_workflow_dispatch_cache_save_when_denied(self):
        bad = """
jobs:
  build:
    runs-on: macos-26
    steps:
      - name: Dispatch save
        if: github.event_name != 'pull_request' && steps.cache.outputs.cache-hit != 'true'
        uses: actions/cache/save@55cc8345863c7cc4c66a329aec7e433d2d1c52a9
"""
        violations = audit_workflow(bad, deny_workflow_dispatch=True)
        self.assertTrue(any("workflow_dispatch" in v for v in violations), violations)


if __name__ == "__main__":
    unittest.main()
