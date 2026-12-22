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
  failed   a command did not, the first being Lake loading the packages: LeanNative or the consumer is at fault
  known    the main leg failed at the one command the consumer's `known` names: still broken, still an issue, but
           the run stays green so that the next break shows
  error    the cell never got as far as the commands (a clone, a toolchain): says nothing about LeanNative
  skipped  the consumer is private, and there is no secret DOWNSTREAM_READ_TOKEN to read it with
"""
from __future__ import annotations

import argparse
import base64
import json
import os
from pathlib import Path
import secrets
import subprocess
import sys
import time

LEANNATIVE = "https://github.com/LeanNative/leannative.git"
LEGS = ("pin", "main")
LOAD = "lake env true"  # loads every package's Lake configuration and builds nothing
TOKEN = "DOWNSTREAM_READ_TOKEN"
GREEN = ("passed", "known", "skipped")  # the results that do not fail the run

# repo       owner/name on GitHub; its default branch's HEAD is what is built
# runner     linux where the packages are Lean alone, macos where building or linking needs Apple's tools
# workspace  the folder `lake` runs in, whose lake-manifest.json pins LeanNative by git; or
# sibling    where, from the consumer's root, it expects a LeanNative checkout. Such a consumer records no commit, so
#            `known_good` is ours: the main commit it was last seen to pass at, which the pin leg builds against. Move
#            it forward when the pin leg fails and main passes: while the pin leg fails, no break by main is reported
# checks     (folder, command), the headless part of what the consumer's own CI (or its README) runs
# known      (command, why): the last of its checks, which main is known to break. Remove it once main passes
# private    True where the public cannot read the repository: it needs the secret, and its output is withheld.
#            Any other consumer that cannot be read (renamed, deleted, made private) is an `error`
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
            (".", "lake build ios-project deskpilot-cli"),
            (".", "lake build journeys"),
        ],
        "known": ("lake build journeys", "its journeys import LeanNative.Journey.Wire and LeanNative.TagDeriving, "
                                         "which LeanNative #127 removed"),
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


def git(*args: str, cwd: Path | None = None, token: str = "", tries: int = 1) -> str:
    """git's output; one that reaches the network is given more than one try."""
    for left in reversed(range(tries)):
        r = subprocess.run(["git", *args], cwd=cwd, env=git_env(token), capture_output=True, text=True)
        if r.returncode == 0:
            return r.stdout
        if left:
            time.sleep(5)
    raise Setup(f"git {' '.join(args)}: {r.stderr.strip()}")


def ls_remote(url: str, ref: str, token: str = "") -> str:
    """The commit `ref` names."""
    out = git("ls-remote", url, ref, token=token, tries=3)
    line = next((x for x in out.splitlines() if x.split("\t")[1:] == [ref]), None)
    if line is None:
        raise Setup(f"{url} has no {ref}")
    return line.split("\t")[0]


def url_of(consumer: str) -> str:
    return f"https://github.com/{CONSUMERS[consumer]['repo']}.git"


def plan(only: str, legs=LEGS, token: str = "") -> list[dict]:
    """The cells: each with the commits both legs of a consumer share, so a push in between cannot tell them apart."""
    names = list(CONSUMERS) if only in ("", "all") else [only]
    for n in names:
        if n not in CONSUMERS:
            raise SystemExit(f"downstream: no consumer {n}; there are {', '.join(CONSUMERS)} (or all)")
    main = ls_remote(LEANNATIVE, "refs/heads/main")
    cells = []
    for n in names:
        public, sha, note = not CONSUMERS[n].get("private"), "", ""
        if public or token:
            try:
                sha = ls_remote(url_of(n), "HEAD", "" if public else token)
            except Setup as e:  # this consumer's cells are an `error`; the others still run
                note = str(e)
        cells += [{"consumer": n, "leg": leg, "runner": CONSUMERS[n]["runner"], "sha": sha, "main": main,
                   "public": public, "note": note} for leg in legs]
    return cells


def clone(url: str, sha: str, to: Path, token: str = "") -> None:
    if to.exists():
        raise Setup(f"{to} exists: give --work an empty folder")
    to.mkdir(parents=True)
    git("init", "-q", cwd=to)
    git("remote", "add", "origin", url, cwd=to)
    git("fetch", "-q", "--depth", "1", "origin", sha, cwd=to, token=token, tries=3)
    git("checkout", "-q", "--detach", "FETCH_HEAD", cwd=to)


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
    # What is downloaded comes first, so that a download that fails is an `error`: the toolchain (elan installs the
    # one lean-toolchain names), then LeanNative's clone, which Lake makes as it loads the packages. Once LeanNative
    # is there at the right commit, packages that do not load are `check`'s to report, as `failed`.
    for command in (["lake", "--version"], LOAD.split()):
        r = subprocess.run(command, cwd=workspace, env=git_env(), capture_output=True, text=True)
        have = leannative_head(cell["consumer"], root)
        if r.returncode != 0 and (command != LOAD.split() or have != rev):
            raise Setup(f"{' '.join(command)}: "
                        f"{(r.stderr + r.stdout).strip() if cell['public'] else 'failed (output withheld)'}")
    if have != rev:
        raise Setup(f"Lake resolved LeanNative {have or 'nowhere'}, not {rev}")
    return rev


def leannative_head(consumer: str, root: Path) -> str:
    """The commit of the LeanNative the consumer builds with, or "" while there is none."""
    c = CONSUMERS[consumer]
    at = root / c["sibling"] if "sibling" in c else root / c["workspace"] / ".lake" / "packages" / "leannative"
    # without its own .git, the answer would be the consumer's commit
    return git("rev-parse", "HEAD", cwd=at).strip() if (at / ".git").exists() else ""


def check(consumer: str, work: Path, log: Path, show: bool = True) -> tuple[str, list[dict]]:
    """Load the packages, then run the consumer's checks in turn, each timed, up to the first that fails."""
    c, root = CONSUMERS[consumer], work / consumer
    env = {k: v for k, v in os.environ.items() if k != TOKEN}
    steps, status = [], "passed"
    # the consumer's output is text, never commands to the runner
    stop = secrets.token_hex(16) if os.environ.get("GITHUB_ACTIONS") and show else ""
    if stop:
        print(f"::stop-commands::{stop}", flush=True)
    with log.open("w", encoding="utf-8") as out:
        for cwd, command in [(c.get("workspace", "."), LOAD), *c["checks"]]:
            head = f"$ (cd {cwd} && {command})"
            print(head, flush=True)
            out.write(head + "\n")
            start = time.monotonic()
            with subprocess.Popen(["bash", "-c", command], cwd=root / cwd, env=env, stdin=subprocess.DEVNULL,
                                  stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace") as p:
                for line in p.stdout:
                    out.write(line)
                    if show:
                        print(line, end="", flush=True)
            code = p.returncode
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
        r = result(cell, "error", note=cell["note"]) if cell["note"] else \
            result(cell, "skipped", note=f"private, and the secret {TOKEN} is not set")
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
            command, why = CONSUMERS[cell["consumer"]].get("known", ("", ""))
            note = ""
            if command and cell["leg"] == "main":
                if status == "failed" and steps[-1]["command"] == command:
                    status, note = "known", why
                elif status == "passed":
                    note = "main no longer breaks it: remove its `known` from CONSUMERS"
            r = result(cell, status, leannative=rev, steps=steps, note=note,
                       seconds=round(sum(s["seconds"] for s in steps), 1))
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
    """The main legs that failed, `known` or not, where the pin leg passed: what LeanNative's main broke."""
    pins = {r["consumer"]: r["status"] for r in results if r["leg"] == "pin"}
    return [r for r in results if r["leg"] == "main" and r["status"] in ("failed", "known")
            and pins.get(r["consumer"]) == "passed"]


def summary(results: list[dict]) -> str:
    rows = ["| consumer | leg | result | consumer SHA | LeanNative SHA | time | |", "|---|---|---|---|---|---|---|"]
    for r in results:
        note = ": ".join(x for x in (f"`{failing(r)}`" if failing(r) else "",
                                     r["note"].replace("\n", " ").replace("|", "\\|")) if x)
        rows.append(f"| {r['consumer']} | {r['leg']} | {r['status']} | {r['sha'][:12] or '-'} | "
                    f"{r['leannative'][:12] or '-'} | {r['seconds']:.0f} s | {note} |")
    broken = [r["consumer"] + (" (known)" if r["status"] == "known" else "") for r in broken_by_main(results)]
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
        *([f"- known: {r['note']}"] if r["note"] else []), f"- latest run: {run_url}", "",
        f"By hand: `python3 -I framework/scripts/downstream.py run {r['consumer']} main --work <an empty folder>`", "",
        "The nightly rewrites this text while it fails (docs/CI.md, \"Downstream\") and closes it once the main "
        "leg passes.", ""])


def gh(*args: str, stdin: str | None = None) -> str:
    return subprocess.run(["gh", *args], input=stdin, check=True, text=True, stdout=subprocess.PIPE).stdout


def report(results: list[dict], run_url: str, gh=gh) -> None:
    """One open issue per consumer main broke, found by its exact title: rewritten in place while main breaks the
    consumer, closed once main's leg passes, and left alone when the night could not tell."""
    listed = json.loads(gh("issue", "list", "--state", "open", "--limit", "1000", "--json", "number,title"))
    issues = {i["title"]: str(i["number"]) for i in listed}
    broken = broken_by_main(results)
    for r in (r for r in results if r["leg"] == "main"):
        title = issue_title(r["consumer"])
        number = issues.get(title)
        if r in broken:
            body = issue_body(r, run_url)
            if number:
                gh("issue", "edit", number, "--body-file", "-", stdin=body)
            else:
                number = gh("issue", "create", "--title", title, "--body-file", "-", stdin=body).strip()
            print(f"{title}: {number}")
        elif number and r["status"] == "passed":
            gh("issue", "close", number, "--comment",
               f"The main leg passes with LeanNative {r['leannative']}: {run_url}")
            print(f"{title}: {number} closed")
    if not broken:
        print("main broke no consumer")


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
        line = f"{r['consumer']} {r['leg']}: {r['status']}"
        line += (f" in {r['seconds']} s" if r["steps"] else "") + (f" ({r['note']})" if r["note"] else "")
        if os.environ.get("GITHUB_ACTIONS") and (r["status"] != "passed" or r["note"]):
            level = {"skipped": "notice", "passed": "notice", "known": "warning"}.get(r["status"], "error")
            line = f"::{level}::{line}"
        print(line.replace("\n", " "))
        return 0 if r["status"] in GREEN else 1
    results = load(json.loads(a.plan), a.results)
    if a.command == "summary":
        print(summary(results))
        return 0 if all(r["status"] in GREEN for r in results) else 1
    report(results, a.run_url)
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Setup as e:
        sys.exit(f"downstream: {e}")
