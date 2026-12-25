#!/usr/bin/env python3
"""Looks for newer commits of everything languages.json names, and keeps the ones that work.

    scripts/update-languages.py [--no-tests]

A language changes as a whole: its grammars, queries and icon. An update that does not compile, does not fit its queries, or finds
mistakes in the example is left out. Then all tests run. If they fail, each language is tried alone.
Pluto has to be built, and so do its tests.
"""

import concurrent.futures as threads
import copy
import functools
import hashlib
import io
import json
import re
import subprocess
import sys
import tarfile
import tempfile
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
FILE = ROOT / "languages.json"
RAW = re.compile(r"https://raw\.githubusercontent\.com/([^/]+/[^/]+)/([0-9a-f]{40})/(.+)")


@functools.cache
def newest(url, branch=None):
    ref = f"refs/heads/{branch}" if branch else "HEAD"
    out = subprocess.run(["git", "ls-remote", url, ref], capture_output=True, text=True, check=True, timeout=60)
    return out.stdout.split()[0]


@functools.cache
def fetch(url):
    with urllib.request.urlopen(urllib.request.Request(url, headers={"User-Agent": "Pluto"}), timeout=60) as r:
        return r.read()


@functools.cache
def contents(url, revision):
    """Stands for the files of a grammar, apart from its tests, bindings and documentation."""
    h = hashlib.sha256()
    with tarfile.open(fileobj=io.BytesIO(fetch(f"{url}/archive/{revision}.tar.gz"))) as tar:
        for m in sorted((m for m in tar if m.isfile()), key=lambda m: m.name.split("/", 1)[-1]):
            name = m.name.split("/", 1)[-1]
            if name == "grammar.js" or name.endswith("/grammar.js") or re.search(r"(^|/)(src|common)/", name):
                h.update(name.encode() + b"\0" + tar.extractfile(m).read())
    return h.hexdigest()


def newer(value):
    """The same entry with every address at its newest commit, where something is different there."""
    if isinstance(value, list):
        return [newer(v) for v in value]
    if isinstance(value, dict):
        value = {k: newer(v) for k, v in value.items()}
        if {"url", "revision"} <= value.keys():
            now = newest(value["url"], value.get("branch"))
            if now != value["revision"]:
                if contents(value["url"], now) != contents(value["url"], value["revision"]):
                    value["revision"] = now
        return value
    if isinstance(value, str) and (m := RAW.fullmatch(value)):
        now = f"https://raw.githubusercontent.com/{m[1]}/{newest('https://github.com/' + m[1])}/{m[3]}"
        if now != value and fetch(now) != fetch(value):
            return now
    return value


def attempt(name, entry):
    """What cannot be read, such as a file that moved, stays as it is."""
    try:
        return newer(copy.deepcopy(entry))
    except Exception as e:
        print(f"{name}: left as it is, because {e}")
        return entry


def texts(old, new):
    """Each text that changed, with what it became."""
    if isinstance(old, dict):
        return {a: b for k in old for a, b in texts(old[k], new[k]).items()}
    if isinstance(old, list):
        return {a: b for o, n in zip(old, new) for a, b in texts(o, n).items()}
    return {} if old == new else {old: new}


def write(before, old, changes):
    """Replaces only the texts that changed, so that the rest of the file stays the way it is laid out."""
    text = before
    for (group, name), entry in changes.items():
        place = re.search(rf'^    "{re.escape(name)}": \{{$.*?^    \}}', text, re.M | re.S)
        block = place[0]
        for a, b in texts(old[group][name], entry).items():
            block = block.replace(json.dumps(a), json.dumps(b))
        text = text[: place.start()] + block + text[place.end() :]
    new = json.loads(text)
    if any(new[g][n] != e for (g, n), e in changes.items()):
        sys.exit("languages.json could not be changed.")
    FILE.write_text(text)


def with_grammars(entry, old):
    """The entry with the grammars it had."""
    parts = {n: with_grammars(p, old["parts"][n]) for n, p in entry.get("parts", {}).items()}
    return entry | {"grammar": old["grammar"]} | ({"parts": parts} if parts else {})


def attempts(before, old, changes):
    """The languages that cannot be used with these changes."""
    write(before, old, changes)
    folder = subprocess.check_output(["swift", "build", "--show-bin-path"], cwd=ROOT, text=True).strip()
    with tempfile.TemporaryDirectory() as to:
        r = subprocess.run([Path(folder) / "Pluto", "--install-grammars", FILE, to], stdout=subprocess.PIPE, text=True)
    print(r.stdout, end="")
    failed = {("languages", line.split(":")[0]) for line in r.stdout.splitlines()}
    if r.returncode and not failed & changes.keys():
        sys.exit("The new list could not be tried.")
    return failed


def tests():
    return subprocess.run([ROOT / "scripts/test.sh"]).returncode == 0


def main():
    before = FILE.read_text()
    old = json.loads(before)
    keys = [(g, n) for g in ("languages", "icons") for n in old[g]]
    with threads.ThreadPoolExecutor(8) as pool:
        entries = list(pool.map(lambda k: attempt(k[1], old[k[0]][k[1]]), keys))
    changes = {k: e for k, e in zip(keys, entries) if e != old[k[0]][k[1]]}
    try:
        if changes:
            failed = attempts(before, old, changes)
            # A newer grammar can be ahead of its queries. Those may still be newer than the ones in use.
            for k in failed & changes.keys():
                changes[k] = with_grammars(changes[k], old[k[0]][k[1]])
            changes = {k: e for k, e in changes.items() if e != old[k[0]][k[1]]}
            if failed & changes.keys():
                failed = attempts(before, old, changes)
                changes = {k: e for k, e in changes.items() if k not in failed}
            write(before, old, changes)
        if changes and "--no-tests" not in sys.argv and not tests():
            print("Together they fail, so each is tried alone.")
            good = {}
            for k, e in changes.items():
                write(before, old, good | {k: e})
                if tests():
                    good[k] = e
                else:
                    print(f"{k[1]}: left as it is, because the tests fail with it.")
            changes = good
            write(before, old, changes)
    except BaseException:
        FILE.write_text(before)
        raise
    if changes:
        print("Updated " + ", ".join(sorted(n for _, n in changes)) + ".")
    else:
        FILE.write_text(before)
        print("Everything is current.")


if __name__ == "__main__":
    main()
