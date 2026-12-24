"""What add-language.py and update-grammars.py share: downloading, and reading nvim-treesitter's list and queries."""
import io, re, subprocess, sys, tarfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
RAW = "https://raw.githubusercontent.com/"
QUERIES = ["highlights", "injections", "folds", "locals"]
LIST = "lua/nvim-treesitter/parsers.lua"


def stop(why):
    sys.exit(f"{Path(sys.argv[0]).stem}: {why}")


def fetch(url, missing=False):
    p = subprocess.run(["/usr/bin/curl", "-sSL", "--proto", "=https", "--retry", "2", "-m", "120", "-w", "%{http_code}", "-o", "-", url], capture_output=True)
    body, code = p.stdout[:-3], p.stdout[-3:]
    if p.returncode == 0 and code == b"200":
        return body
    if missing and code == b"404":
        return None
    stop(f"could not download {url} ({code.decode() or 'no answer'} {p.stderr.decode().strip()})")


def run(command, folder=ROOT, **more):
    p = subprocess.run([str(c) for c in command], cwd=folder, capture_output=True, text=True, **more)
    if p.returncode: stop(f"{' '.join(str(c) for c in command[:4])}… failed:\n{(p.stdout + p.stderr).strip()[-3000:]}")
    return p.stdout


def read_archive():
    """nvim-treesitter's list and queries as they are now, by path."""
    files = {}
    with tarfile.open(fileobj=io.BytesIO(fetch("https://codeload.github.com/nvim-treesitter/nvim-treesitter/tar.gz/refs/heads/main"))) as t:
        for m in t:
            path = m.name.partition("/")[2]
            if m.isfile() and path.endswith((".scm", "parsers.lua", "filetypes.lua")): files[path] = t.extractfile(m).read()
    return files


def entry(lua, id):
    """Where the grammar of a language is: address, revision, folder, and whether its parser has to be generated."""
    m = re.search(r"^  %s = \{\n(.*?)^  \}," % re.escape(id), lua, re.S | re.M)
    if not m:
        near = [n for n in re.findall(r"^  (\w+) = \{", lua, re.M) if id[:3] in n]
        stop(f"Neovim's list has no {id}." + (f" It has {', '.join(near)}." if near else ""))
    def value(k):
        v = re.search(r"\b%s = '([^']*)'" % k, m[1])
        return v and v[1]
    if not value("url") or not value("revision"):
        stop(f"Neovim's list does not say where the grammar of {id} comes from.")
    return value("url"), value("revision"), value("location") or ".", "generate" if "generate = true" in m[1] else "ready"


def queries_for(files, id):
    """The queries of a language and of those it inherits from, by language and file name."""
    wanted, out = [id], {}
    while wanted:
        l = wanted.pop()
        if l in out: continue
        out[l] = {f"{q}.scm": files[p] for q in QUERIES if (p := f"runtime/queries/{l}/{q}.scm") in files}
        for q in out[l].values():
            for m in re.findall(r"^;+\s*inherits\s*:?\s*([\w,() ]+)$", q.decode(), re.M): wanted += [i.strip(" ()") for i in m.split(",")]
    return out
