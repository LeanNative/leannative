"""LeanNative's consumers, each built against the LeanNative it pins and against this repository's main.

.github/workflows/downstream.yml runs this nightly (docs/CI.md, "Downstream"), one job per consumer and leg:

  pin    the consumer's HEAD as it is
  main   the same HEAD with LeanNative replaced by main's commit. Nothing the consumer tracks is edited: where it
         requires LeanNative by git, Lake's own .lake/package-overrides.json names the other commit; where it
         requires a checkout beside its own, that checkout is at the other commit

By hand, the same commands (WORK is any folder; the consumer is cloned into it, never your own checkout):

  python3 -I framework/scripts/downstream.py run winnow main --work WORK

`run` is `plan`, `fetch` and `check` in turn. A cell's result is one of
  passed   every command exited 0
  failed   a command did not: LeanNative or the consumer is at fault
  error    the cell never got as far as the commands (a clone, a toolchain): says nothing about LeanNative
  skipped  the repository cannot be read without the secret DOWNSTREAM_READ_TOKEN, and there is none
"""
from __future__ import annotations

import argparse
import base64
import json
import os
from pathlib import Path
import re
import secrets
import subprocess
import sys
import time

LEANNATIVE = "https://github.com/LeanNative/leannative.git"
LEGS = ("pin", "main")
TOKEN = "DOWNSTREAM_READ_TOKEN"

# repo       owner/name on GitHub; its default branch's HEAD is what is built
# runner     linux where the packages are Lean alone, macos where building or linking needs Apple's tools
# workspace  the folder `lake` runs in, whose lake-manifest.json pins LeanNative by git; or
# sibling    where, from the consumer's root, it expects a LeanNative checkout. Such a consumer records no commit, so
#            `known_good` is ours: the main commit it was last seen to pass at, which the pin leg builds against
# checks     (folder, command), the headless part of what the consumer's own CI (or its README) runs
CONSUMERS = {
    "mailvault": {
        "repo": "posix4e/mailvault",
        "runner": "macos",  # links CryptoKit and the system's Swift
        "workspace": "app-tests",
        "checks": [
            ("app-tests", "lake build apptest loadtest app/App app/ios-project app/journeys"),
            ("app-tests", ".lake/build/bin/apptest"),
        ],
    },
    "winnow": {
        "repo": "winnowwallet/winnow-lean",
        "runner": "linux",
        "workspace": "LeanApp",
        "checks": [
            ("LeanApp", "lake build WinnowApp ios-project journeys backend-test records-test multisig-app-test "
                        "ledger-transport-test cloud-backup-test device-sync-test"),
            ("LeanApp", ".lake/build/bin/records-test"),
            ("LeanApp", ".lake/build/bin/multisig-app-test"),
            ("LeanApp", ".lake/build/bin/ledger-transport-test"),
            ("LeanApp", ".lake/build/bin/cloud-backup-test"),
            ("LeanApp", ".lake/build/bin/device-sync-test"),
        ],
    },
    "deskpilot": {
        "repo": "posix4e/deskpilot",
        "runner": "macos",  # its native package is Objective-C against AppKit and IOKit
        "sibling": "../leannative",
        "known_good": "81d874ff2c81d8e77453b2ca01ac182f63cd3708",
        "checks": [
            (".", "lake build"),
            (".", "lake test"),
            (".", "lake build ios-project journeys deskpilot-cli"),
        ],
    },
    "book": {
        "repo": "posix4e/growing-verified-systems",
        "runner": "linux",
        "workspace": "code/vouch",
        "checks": [
            ("code/vouch", "lake build"),
            ("code/vouch", "scripts/check-no-sorry"),
            ("code/vouch", "scripts/check-pin"),
            ("code/vouch", "negative/check.sh"),
            ("code/vouch", "scripts/check-core"),
            ("code/vouch", ".lake/build/bin/vouch-test"),
            ("code/vouch", ".lake/build/bin/vouch-fuzz"),
        ],
    },
}


class Setup(Exception):
    """The cell could not be set up: an `error`, never a `failed`."""


def git_env(token: str = "") -> dict:
    """An environment in which git asks nobody and uses no stored credential, only `token` when given one."""
    env = {k: v for k, v in os.environ.items() if k != TOKEN}
    env.update(GIT_TERMINAL_PROMPT="0", GIT_CONFIG_COUNT="1", GIT_CONFIG_KEY_0="credential.helper", GIT_CONFIG_VALUE_0="")
    if token:
        basic = base64.b64encode(f"x-access-token:{token}".encode()).decode()
        env.update(GIT_CONFIG_COUNT="2", GIT_CONFIG_KEY_1="http.https://github.com/.extraheader",
                   GIT_CONFIG_VALUE_1=f"AUTHORIZATION: basic {basic}")
    return env


def ls_remote(url: str, ref: str, token: str = "") -> str | None:
    """The commit `ref` names, or None when GitHub does not show the repository to this reader."""
    r = subprocess.run(["git", "ls-remote", url, ref], env=git_env(token), capture_output=True, text=True)
    if r.returncode == 0:
        line = next((x for x in r.stdout.splitlines() if x.split("\t")[1:] == [ref]), None)
        if line is None:
            raise Setup(f"{url} has no {ref}")
        return line.split("\t")[0]
    if re.search(r"could not read Username|Repository not found|Authentication failed|error: 40[134]", r.stderr):
        return None
    raise Setup(f"git ls-remote {url}: {r.stderr.strip()}")


def url_of(consumer: str) -> str:
    return f"https://github.com/{CONSUMERS[consumer]['repo']}.git"


def plan(only: str, legs=LEGS, token: str = "") -> list[dict]:
    """The cells: each with the commits both legs of a consumer share, so a push in between cannot tell them apart."""
    names = list(CONSUMERS) if only in ("", "all") else [only]
    for n in names:
        if n not in CONSUMERS:
            raise SystemExit(f"downstream: no consumer {n}; there are {', '.join(CONSUMERS)} (or all)")
    main = ls_remote(LEANNATIVE, "refs/heads/main")
    if not main:
        raise Setup("LeanNative's main cannot be read")
    cells = []
    for n in names:
        sha = ls_remote(url_of(n), "HEAD")
        public = sha is not None
        if not public and token:
            sha = ls_remote(url_of(n), "HEAD", token)
            if sha is None:
                raise Setup(f"{CONSUMERS[n]['repo']} cannot be read, even with {TOKEN}")
        cells += [{"consumer": n, "leg": leg, "runner": CONSUMERS[n]["runner"], "sha": sha or "", "main": main,
                   "public": public} for leg in legs]
    return cells


def clone(url: str, sha: str, to: Path, token: str = "") -> None:
    if to.exists():
        raise Setup(f"{to} exists: give --work an empty folder")
    to.mkdir(parents=True)
    for args in (["init", "-q"], ["remote", "add", "origin", url], ["fetch", "-q", "--depth", "1", "origin", sha],
                 ["checkout", "-q", "--detach", "FETCH_HEAD"]):
        r = subprocess.run(["git", *args], cwd=to, env=git_env(token), capture_output=True, text=True)
        if r.returncode != 0:
            raise Setup(f"git {args[0]} {url} {sha}: {r.stderr.strip()}")


def manifest_entry(workspace: Path) -> dict:
    packages = json.loads((workspace / "lake-manifest.json").read_text())["packages"]
    entry = next((p for p in packages if p["name"] == "leannative"), None)
    if entry is None or entry["type"] != "git":
        raise Setup(f"{workspace}/lake-manifest.json pins no leannative by git")
    return entry


def fetch(cell: dict, work: Path, token: str = "") -> str:
    """Clone the consumer, put the leg's LeanNative in place, and return its commit."""
    c = CONSUMERS[cell["consumer"]]
    root = work / cell["consumer"]
    clone(url_of(cell["consumer"]), cell["sha"], root, "" if cell["public"] else token)
    if "sibling" in c:
        rev = cell["main"] if cell["leg"] == "main" else c["known_good"]
        clone(LEANNATIVE, rev, (root / c["sibling"]).resolve())
        workspace = root
    else:
        workspace = root / c["workspace"]
        entry = manifest_entry(workspace)
        rev = entry["rev"]
        if cell["leg"] == "main":
            rev = cell["main"]
            (workspace / ".lake").mkdir(exist_ok=True)
            (workspace / ".lake" / "package-overrides.json").write_text(json.dumps(
                {"version": "1.3.0", "packages": [{**entry, "rev": rev, "inputRev": rev}]}, indent=1))
    # The toolchain (elan installs the one lean-toolchain names) and LeanNative's clone, so that a download that
    # fails is an `error` here and not a broken consumer below.
    r = subprocess.run(["lake", "env", "true"], cwd=workspace, env=git_env(), capture_output=True, text=True)
    if r.returncode != 0:
        raise Setup(f"lake env true: {(r.stderr + r.stdout).strip() if cell['public'] else 'failed (output withheld)'}")
    have = leannative_head(cell["consumer"], root)
    if have != rev:
        raise Setup(f"Lake resolved LeanNative {have}, not {rev}")
    return rev


def leannative_head(consumer: str, root: Path) -> str:
    c = CONSUMERS[consumer]
    at = root / c["sibling"] if "sibling" in c else root / c["workspace"] / ".lake" / "packages" / "leannative"
    return subprocess.run(["git", "rev-parse", "HEAD"], cwd=at, capture_output=True, text=True, check=True).stdout.strip()


def check(consumer: str, work: Path, log: Path, show: bool = True) -> tuple[str, list[dict]]:
    """Run the consumer's checks in turn, each timed, up to the first that fails."""
    root = work / consumer
    env = {k: v for k, v in os.environ.items() if k != TOKEN}
    steps, status = [], "passed"
    # the consumer's output is text, never commands to the runner
    stop = secrets.token_hex(16) if os.environ.get("GITHUB_ACTIONS") and show else ""
    if stop:
        print(f"::stop-commands::{stop}", flush=True)
    with log.open("w", encoding="utf-8") as out:
        for cwd, command in CONSUMERS[consumer]["checks"]:
            head = f"$ (cd {cwd} && {command})"
            print(head, flush=True)
            out.write(head + "\n")
            start = time.monotonic()
            p = subprocess.Popen(["bash", "-c", command], cwd=root / cwd, env=env, stdin=subprocess.DEVNULL,
                                 stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace")
            for line in p.stdout:
                out.write(line)
                if show:
                    print(line, end="", flush=True)
            code = p.wait()
            seconds = round(time.monotonic() - start, 1)
            print(f"exit {code}, {seconds} s", flush=True)
            steps.append({"cwd": cwd, "command": command, "exit": code, "seconds": seconds})
            if code != 0:
                status = "failed"
                break
    if stop:
        print(f"::{stop}::", flush=True)
    return status, steps


def result(cell: dict, status: str, **more) -> dict:
    return {**{k: cell[k] for k in ("consumer", "leg", "sha", "main", "public")}, "status": status,
            "leannative": "", "seconds": 0, "steps": [], "note": "", **more}


def run_cell(cell: dict, work: Path, out: Path) -> dict:
    """fetch and check, and the result written to <out>/<consumer>-<leg>.json, whatever happens."""
    out.mkdir(parents=True, exist_ok=True)
    name = f"{cell['consumer']}-{cell['leg']}"
    token = os.environ.pop(TOKEN, "")
    if not cell["sha"]:
        r = result(cell, "skipped", note=f"not readable without the secret {TOKEN}, which is not set")
    else:
        try:
            rev = fetch(cell, work, token)
        except Setup as e:
            r = result(cell, "error", note=str(e))
        else:
            print(f"{name}: consumer {cell['sha']}, LeanNative {rev}", flush=True)
            # a private consumer's sources would show in its build output, and this repository's logs are public
            log = out / f"{name}.log" if cell["public"] else work / f"{name}.log"
            status, steps = check(cell["consumer"], work, log, show=cell["public"])
            r = result(cell, status, leannative=rev, steps=steps, seconds=round(sum(s["seconds"] for s in steps), 1))
    (out / f"{name}.json").write_text(json.dumps(r, indent=1) + "\n")
    return r


def load(cells: list[dict], results: Path) -> list[dict]:
    """Each planned cell's result; one whose job left none (cancelled, timed out, no runner) is an `error`."""
    found = []
    for cell in cells:
        f = results / f"{cell['consumer']}-{cell['leg']}.json"
        found.append(json.loads(f.read_text()) if f.exists() else
                     result(cell, "error", note="its job left no result (no runner, cancelled or timed out)"))
    return found


def failing(r: dict) -> str:
    return next((f"(cd {s['cwd']} && {s['command']})" for s in r["steps"] if s["exit"] != 0), "")


def broken_by_main(results: list[dict]) -> list[dict]:
    """The main legs that failed where the pin leg passed: what LeanNative's main broke."""
    pins = {r["consumer"]: r["status"] for r in results if r["leg"] == "pin"}
    return [r for r in results if r["leg"] == "main" and r["status"] == "failed" and pins.get(r["consumer"]) == "passed"]


def summary(results: list[dict]) -> str:
    rows = ["| consumer | leg | result | consumer SHA | LeanNative SHA | time | |", "|---|---|---|---|---|---|---|"]
    for r in results:
        note = r["note"].replace("\n", " ").replace("|", "\\|") or (f"`{failing(r)}`" if failing(r) else "")
        rows.append(f"| {r['consumer']} | {r['leg']} | {r['status']} | {r['sha'][:12] or '-'} | "
                    f"{r['leannative'][:12] or '-'} | {r['seconds']:.0f} s | {note} |")
    broken = [r["consumer"] for r in broken_by_main(results)]
    if broken:
        rows += ["", f"LeanNative's main breaks: {', '.join(broken)}."]
    return "\n".join(["## Downstream", "", *rows, ""])


def issue_title(consumer: str) -> str:
    return f"downstream: {consumer} breaks on main"


def issue_body(r: dict, run_url: str) -> str:
    return "\n".join([
        f"`{CONSUMERS[r['consumer']]['repo']}` passes its headless checks on the nightly's pin leg and fails "
        "them with this repository's main.", "",
        f"- consumer: {r['sha']}", f"- LeanNative main: {r['leannative']}", f"- failed: `{failing(r)}`",
        f"- latest run: {run_url}", "",
        f"By hand: `python3 -I framework/scripts/downstream.py run {r['consumer']} main --work <an empty folder>`", "",
        "The nightly rewrites this text while it fails (docs/CI.md, \"Downstream\"). Close it once the main leg passes.", ""])


def gh(*args: str, stdin: str | None = None) -> str:
    return subprocess.run(["gh", *args], input=stdin, check=True, text=True, stdout=subprocess.PIPE).stdout


def report(results: list[dict], run_url: str, gh=gh) -> None:
    """One open issue per consumer main broke, found by its exact title and rewritten in place."""
    broken = broken_by_main(results)
    if not broken:
        print("main broke no consumer")
        return
    issues = json.loads(gh("issue", "list", "--state", "open", "--limit", "1000", "--json", "number,title"))
    for r in broken:
        title, body = issue_title(r["consumer"]), issue_body(r, run_url)
        number = next((str(i["number"]) for i in issues if i["title"] == title), None)
        if number:
            gh("issue", "edit", number, "--body-file", "-", stdin=body)
        else:
            number = gh("issue", "create", "--title", title, "--body-file", "-", stdin=body).strip()
        print(f"{title}: {number}")


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="command", required=True)
    p = sub.add_parser("plan", help="the cells, as JSON")
    p.add_argument("--consumer", default="all")
    p = sub.add_parser("cell", help="run one planned cell")
    p.add_argument("--cell", required=True, help="one element of plan's JSON")
    p.add_argument("--work", type=Path, required=True)
    p.add_argument("--out", type=Path, required=True)
    p = sub.add_parser("run", help="plan and run one consumer's leg")
    p.add_argument("consumer", choices=list(CONSUMERS))
    p.add_argument("leg", choices=LEGS)
    p.add_argument("--work", type=Path, required=True)
    for name in ("summary", "report"):
        p = sub.add_parser(name)
        p.add_argument("--plan", required=True)
        p.add_argument("--results", type=Path, required=True)
        if name == "report":
            p.add_argument("--run-url", required=True)
    a = ap.parse_args(argv)
    if a.command == "plan":
        print(json.dumps(plan(a.consumer, token=os.environ.get(TOKEN, ""))))
        return 0
    if a.command in ("cell", "run"):
        if a.command == "cell":
            cell, out = json.loads(a.cell), a.out
        else:
            cell, out = plan(a.consumer, (a.leg,), os.environ.get(TOKEN, ""))[0], a.work / "results"
        r = run_cell(cell, a.work.resolve(), out.resolve())
        line = f"{r['consumer']} {r['leg']}: {r['status']}" + (f" ({r['note']})" if r["note"] else f" in {r['seconds']} s")
        annotate = {"skipped": "::notice::", "passed": ""}.get(r["status"], "::error::") if os.environ.get("GITHUB_ACTIONS") else ""
        print(annotate + line.replace("\n", " "))
        return 0 if r["status"] in ("passed", "skipped") else 1
    results = load(json.loads(a.plan), a.results)
    if a.command == "summary":
        print(summary(results))
        return 0 if all(r["status"] in ("passed", "skipped") for r in results) else 1
    report(results, a.run_url)
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Setup as e:
        sys.exit(f"downstream: {e}")
