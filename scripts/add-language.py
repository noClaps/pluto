#!/usr/bin/env python3
"""Adds a language to Pluto: grammar, queries, entry, example, icon, language server and docs.

    scripts/add-language.py zig

The id is the one in nvim-treesitter's list. Everything is looked up and checked before any file changes.
What it cannot find out, or gets wrong, can be given with an option. See docs/adding-a-language.md.
"""
import argparse, io, json, os, re, shutil, subprocess, sys, tarfile, tempfile, zipfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from urllib.parse import quote

ROOT = Path(__file__).resolve().parent.parent
RAW = "https://raw.githubusercontent.com/"
QUERIES = ["highlights", "injections", "folds", "locals"]
# Where the language server protocol's name is not Neovim's.
PROTOCOL = {"bash": "shellscript", "c_sharp": "csharp", "objc": "objective-c", "commonlisp": "lisp", "make": "makefile", "vimdoc": "help", "perl": "perl", "diff": "diff"}
notes = []


def stop(why):
    sys.exit(f"add-language: {why}")


def fetch(url, missing=False):
    p = subprocess.run(["/usr/bin/curl", "-sSL", "--proto", "=https", "--retry", "2", "-m", "120", "-w", "%{http_code}", "-o", "-", url], capture_output=True)
    body, code = p.stdout[:-3], p.stdout[-3:]
    if p.returncode == 0 and code == b"200":
        return body
    if missing and code == b"404":
        return None
    stop(f"could not download {url} ({code.decode() or 'no answer'} {p.stderr.decode().strip()})")


def plain(name):
    return re.sub(r"[^a-z0-9+#]", "", name.lower())


def swift(text):
    out = {"\\": "\\\\", '"': '\\"', "\n": "\\n", "\t": "\\t", "\r": "\\r"}
    return '"' + "".join(out.get(c) or (c if ord(c) >= 32 else "\\u{%x}" % ord(c)) for c in text) + '"'


def strings(items):
    return "[" + ", ".join(swift(i) for i in items) + "]"


# What each list says about the language

def neovims_entry(lua, id):
    m = re.search(r"^  %s = \{\n(.*?)^  \}," % re.escape(id), lua, re.S | re.M)
    if not m:
        near = [n for n in re.findall(r"^  (\w+) = \{", lua, re.M) if plain(id)[:3] in plain(n)]
        stop(f"Neovim's list has no {id}." + (f" It has {', '.join(near)}." if near else ""))
    def value(k):
        v = re.search(r"\b%s = '([^']*)'" % k, m[1])
        return v and v[1]
    if not value("url") or not value("revision"):
        stop(f"Neovim's list does not say where the grammar of {id} comes from.")
    if value("branch"):
        notes.append(f"The grammar comes from the branch {value('branch')}.")
    return value("url"), value("revision"), value("location") or ".", "generate" if "generate = true" in m[1] else "ready"


def linguist(text, names):
    """GitHub's entry for a language, and every extension that is some language's main one."""
    entries, name, key = {}, None, None
    for line in text.splitlines():
        if re.match(r"^\S.*:$", line) and not line.startswith("#"):
            name = line[:-1].strip("\"'"); entries[name] = {}; key = None
        elif name and (m := re.match(r"^  (\w+):\s*(.*)$", line)):
            key = m[1]; entries[name][key] = m[2].strip("\"'") if m[2] else []
        elif name and key and (m := re.match(r"^  - (.*)$", line)):
            entries[name][key].append(m[1].strip("\"'"))
    main = {e["extensions"][0][1:].lower() for e in entries.values() if e.get("extensions")}
    for match in (lambda n, e: plain(n) in names, lambda n, e: any(plain(a) in names for a in e.get("aliases", []))):
        for n, e in entries.items():
            if match(n, e):
                return n, e, main
    return None, {}, main


def comments(filetype):
    """Neovim's comment and indentation settings for a kind of file."""
    text, wanted, seen = "", [filetype], set()
    while wanted:
        f = wanted.pop(0); seen.add(f)
        for e in ("vim", "lua"):
            text = (fetch(f"{RAW}neovim/neovim/master/runtime/ftplugin/{f}.{e}", missing=True) or b"").decode("utf-8", "replace") + "\n" + text
        wanted += [n for n in re.findall(r"^\s*runtime!? ftplugin/(\w+)[.\[]", text, re.M) if n not in seen and n not in wanted]
    text = "\n".join(l for l in text.splitlines() if not re.match(r'\s*("|--)', l) and "undo_ftplugin" not in l)
    line = block = None
    for m in re.finditer(r"commentstring\s*=\s*(?:'([^'\n]*)'|\"([^\"\n]*)\"|((?:\\.|[^\s|\\])+))", text):
        before, found, after = re.sub(r"\\(.)", r"\1", m[1] or m[2] or m[3]).partition("%s")
        if found and after.strip(): block = (before.strip(), after.strip())
        elif found and before.strip(): line = before.strip()
    for m in re.finditer(r"\bcomments\s*=\s*(?:'([^'\n]*)'|\"([^\"\n]*)\"|((?:\\.|[^\s|\\])+))", text):
        parts = [p.split(":", 1) for p in re.split(r"(?<!\\),", re.sub(r"\\([ |\"])", r"\1", m[1] or m[2] or m[3])) if ":" in p]
        pairs = [(v.strip(), next((w.strip() for l, w in parts[i:] if "e" in l), "")) for i, (k, v) in enumerate(parts) if "s" in k and not v.startswith("*")]
        if not block and pairs: block = min((x for x in pairs if x[1]), key=lambda x: len(x[0]), default=None)
        if not line:
            singles = [v.strip() for k, v in parts if not set(k) & set("smefn") and v.strip()]
            line = "//" if "//" in singles else min(singles, key=len) if singles else None
    if not block and "comments&" in text: block = ("/*", "*/") # Neovim's default
    width = re.findall(r"(?:shiftwidth|\bsw)\s*=\s*([1-9]\d*)", text)
    return line, block, bool(re.search(r"\bnoexpandtab\b|expandtab = false", text)), int(width[-1]) if width else 4


# The example that updated grammars are checked against

CHECKER = r"""
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <tree_sitter/api.h>
const TSLanguage *GRAMMAR(void);
static void kinds(TSNode n) { if (ts_node_is_named(n)) printf(" %s", ts_node_type(n)); for (uint32_t i = 0; i < ts_node_child_count(n); i++) kinds(ts_node_child(n, i)); }
int main(int c, char **v) {
  TSParser *p = ts_parser_new(); if (!ts_parser_set_language(p, GRAMMAR())) return 3;
  for (int i = 1; i < c; i++) {
    FILE *f = fopen(v[i], "rb"); fseek(f, 0, SEEK_END); long n = ftell(f); rewind(f); char *s = malloc(n + 1); fread(s, 1, n, f); fclose(f);
    TSTree *t = ts_parser_parse_string(p, 0, s, n); TSNode r = ts_tree_root_node(t); printf("%s", ts_node_has_error(r) ? "bad" : "good"); kinds(r); puts(""); ts_tree_delete(t); free(s);
  }
}
"""


class Grammar:
    def __init__(self, id, folder, work):
        self.work, self.program = work, work / "check"
        (work / "check.c").write_text(CHECKER)
        sources = [folder / "src/parser.c"] + ([folder / "src/scanner.c"] if (folder / "src/scanner.c").exists() else [])
        run(["xcrun", "clang", "-w", f"-DGRAMMAR=tree_sitter_{id}", f"-I{folder / 'src'}", "-c", *sources], work)
        run(["xcrun", "clang", "-w", f"-DGRAMMAR=tree_sitter_{id}", f"-I{ROOT / 'Packages/TreeSitter/include'}", "check.c", *(s.stem + ".o" for s in sources), str(ROOT / "core/target/release/libpluto_core.a"), "-liconv", "-lc++", "-framework", "CoreFoundation", "-framework", "Security", "-o", "check"], work)

    def read(self, texts):
        """For each text the names of its parts, or None if the grammar finds a mistake."""
        files = []
        for i, t in enumerate(texts):
            files.append(self.work / f"{i}.txt"); files[-1].write_bytes(t.encode())
        p = subprocess.run([self.program, *files], capture_output=True, text=True)
        if p.returncode == 3: stop("the grammar was made for another version of tree-sitter.")
        lines = p.stdout.splitlines()
        return [set(l.split()[1:]) if l.startswith("good") else None for l in lines] + [None] * (len(texts) - len(lines))


def example(grammar, folder, repo):
    """Joins tests of the grammar until they have most of its parts."""
    cases, seen = [], set()
    for place in [folder / "test/corpus", folder / "corpus", repo / "test/corpus", repo / "corpus"]:
        for f in sorted(place.rglob("*")) if place.is_dir() and not cases else []:
            if not f.is_file(): continue
            text = f.read_bytes().decode("utf-8", "replace").replace("\r\n", "\n")
            parts = re.split(r"^={3,}[^\n=]*\n((?:(?!={3,})[^\n]*\n)+)={3,}[^\n]*\n", text, flags=re.M)
            for title, body in zip(parts[1::2], parts[2::2]):
                code, _, tree = body.partition("\n---")
                code = code.strip("\n") + "\n"
                if ":error" in title or ":skip" in title or "(ERROR" in tree or "(MISSING" in tree or not 5 < len(code) <= 400 or code in seen: continue
                seen.add(code); cases.append(code)
    parts = grammar.read(cases); left = [(c, p) for c, p in zip(cases, parts) if p]
    text, have = "", set()
    while left and len(text) < 900:
        left.sort(key=lambda x: -len(x[1] - have) / (len(x[0]) + 40)); best = [x for x in left[:12] if len(x[1] - have) > 1]
        if not best: break
        for x, found in zip(best, grammar.read([text + c for c, _ in best])):
            left.remove(x)
            if found and found > have: text += x[0]; have = found; break
    return text


def small_file(grammar, repo, github_name, extensions):
    """For a grammar without tests: a short file from GitHub's samples or the grammar's own repository."""
    ends = tuple("." + e for e in extensions); listed = fetch("https://api.github.com/repos/github-linguist/linguist/contents/samples/" + quote(github_name), missing=True) if github_name else None
    files = [f["download_url"] for f in json.loads(listed or b"[]") if f["type"] == "file" and 50 < f["size"] <= 3000][:12]
    with ThreadPoolExecutor() as pool: texts = [t.decode("utf-8", "replace") for t in pool.map(fetch, files)]
    texts += [f.read_text(errors="replace") for f in sorted(repo.rglob("*")) if f.is_file() and f.name.endswith(ends) and 50 < f.stat().st_size <= 3000][:20]
    texts = [t.replace("\r\n", "\n") for t in texts]
    good = [(len(p) - len(t) / 100, t) for t, p in zip(texts, grammar.read(texts)) if p]
    return max(good)[1] if good else ""


# The language server

def servers(registry, names):
    out = []
    for p in registry:
        spoken = {plain(l) for l in p.get("languages", [])}
        if "LSP" in p.get("categories", []) and not p.get("deprecation") and spoken & names and len(spoken) <= 12: out.append(p) # more is a spelling checker or the like
    return out


def server(p, id, spoken):
    """The entry for a server in Mason's list, as Swift."""
    name, source = p["name"], p["source"]; kind, _, rest = source["id"][4:].partition("/"); package, _, _ = rest.rpartition("@"); package = package.replace("%40", "@")
    program = next(iter(p.get("bin", {name: ""}))); target = p.get("bin", {}).get(program, ""); command = [program]
    config = p.get("neovim", {}).get("lspconfig")
    lua = (fetch(f"{RAW}neovim/nvim-lspconfig/master/lsp/{config}.lua", missing=True) or b"").decode() if config else ""
    if m := re.search(r"\bcmd = \{([^{}]*)\}", lua):
        command = re.findall(r"'([^']*)'|\"([^\"]*)\"", m[1]); command = [a or b for a, b in command] or [program]
    else: notes.append(f"Check how {name} is started: {p['homepage']}")
    program, arguments, own, origin, needs = command[0], command[1:], None, None, None
    if kind == "npm":
        info = json.loads(fetch(f"https://registry.npmjs.org/{package}/latest")); bins = info.get("bin", {})
        path = bins if isinstance(bins, str) else bins.get(program)
        if path and not source.get("extra_packages"): origin, own = f"npm({swift(package)})", ["bun", os.path.normpath(f"node_modules/{package}/{path}")] + arguments
        else: notes.append(f"Pluto cannot install {name} by itself: it needs more than one package.")
    elif kind == "github" and "asset" in source:
        assets = source["asset"] if isinstance(source["asset"], list) else [source["asset"]]
        for want in ("darwin_arm64", "darwin", "unix"):
            found = [a for a in assets if want in ([a["target"]] if isinstance(a.get("target"), str) else a.get("target", []))]
            if found: break
        if found and isinstance(found[0]["file"], str):
            a = found[0]; file, _, inside = a["file"].partition(":"); file = re.sub(r"\{\{.*?\}\}", "*", file); path = a.get("bin", program)
            if m := re.search(r"source\.asset\.bin\.(\w+)", target): path = path[m[1]]
            if isinstance(path, dict): path = path.get("lsp") or next(iter(path.values()))
            path = path.split(":")[-1]; path = path[len(inside):] if inside and path.startswith(inside) else path
            # A single file gets the program's own name; a path with a version in it is found by its last part.
            if not re.search(r"\.(zip|tar\.gz|tar\.xz|tgz)$", file): path = program
            elif "{{" in path: path = path.split("/")[-1]
            release = json.loads(fetch(f"https://api.github.com/repos/{package}/releases/latest")); a, star, b = file.partition("*")
            hits = [x for x in release["assets"] if (x["name"].startswith(a) and x["name"].endswith(b) if star else x["name"] == file)]
            if "*" in b or not hits: notes.append(f"Pluto cannot install {name} by itself: its latest release has no {file}.")
            elif not hits[0].get("digest"): notes.append(f"Pluto cannot install {name} by itself: its downloads have no checksum.")
            elif re.search(r"\.(tgz|tar\.(bz2|zst)|jar|vsix|dmg|pkg)$", file): notes.append(f"Pluto cannot install {name} by itself: it cannot unpack {file}.")
            else: origin, own = f"github({swift(package)}, {swift(file)}, {swift(path)})", [path] + arguments
    elif kind == "golang" and "#" not in source["id"]:
        origin, own = f'["kind": "go", "proxy": "https://proxy.golang.org", "package": {swift(package)}, "program": {swift(program)}]', [program] + arguments
        needs = '("go", "Install Go from go.dev to get completion and errors here.")'
    if not own:
        needs = f"({swift(program)}, {swift(f'Install {name} to get completion and errors here. See ' + p['homepage'].split('://')[-1].rstrip('/') + '.')})"
    entry = f".init(id: {swift(name)}, languages: [{swift(id)}: {swift(spoken)}], commands: [{strings(command)}]"
    if own: entry += f", source: {origin}, own: {strings(own)}"
    return entry + (f", needs: {needs}" if needs else "") + "),"


# The icon

def icon(names, file):
    """The logo, and how to tint it: with the text's colour, only on dark, or not at all."""
    if file: svg = Path(file).read_text()
    else:
        logos = json.loads(fetch(RAW + "devicons/devicon/master/devicon.json"))
        found = next((l for n in names for l in logos if plain(l["name"]) == n), None) or next((l for l in logos if {plain(a) for a in l.get("altnames", [])} & set(names)), None)
        if not found: return None, None
        kind = next((v for v in ("original", "plain") if v in found["versions"]["svg"]), found["versions"]["svg"][0])
        svg = fetch(f"{RAW}devicons/devicon/master/icons/{found['name']}/{found['name']}-{kind}.svg").decode()
    if m := re.search(r'viewBox="([^"]+)"', svg):
        x, y, w, h = map(float, re.split(r"[\s,]+", m[1].strip())); side = max(w, h)
        if w != h: svg = svg.replace(m[0], 'viewBox="%g %g %g %g"' % (x - (side - w) / 2, y - (side - h) / 2, side, side), 1)
    colours = set(c.lower() for c in re.findall(r"(?:fill|stroke|stop-color)\s*[=:]\s*[\"']?(#[0-9a-fA-F]{3,6}|white|black)", svg))
    def rgb(c):
        c = {"white": "#fff", "black": "#000"}.get(c, c)[1:]; c = "".join(x * 2 for x in c) if len(c) == 3 else c.ljust(6, "0"); return [int(c[i:i + 2], 16) for i in (0, 2, 4)]
    def light(c): return sum(a * b for a, b in zip(rgb(c), (0.299, 0.587, 0.114))) / 255
    if "Gradient" in svg: return svg, None
    if not colours or all(max(rgb(c)) < 40 for c in colours): return svg, ".labelColor"
    if len(colours) == 1 and light(c := colours.pop()) < 0.35:
        return svg, "dyn(0x%s, 0x%s)" % ("".join("%02X" % v for v in rgb(c)), "".join("%02X" % ((v + 255) // 2) for v in rgb(c)))
    if any(light(c) < 0.2 for c in colours): notes.append("The icon has dark parts. Look at it on a dark background; `darkTints` in App/Style.swift can help.")
    return svg, None


# Changing the files

def run(command, folder=ROOT, **more):
    p = subprocess.run([str(c) for c in command], cwd=folder, capture_output=True, text=True, **more)
    if p.returncode: stop(f"{' '.join(str(c) for c in command[:4])}… failed:\n{(p.stdout + p.stderr).strip()[-3000:]}")
    return p.stdout


class Edits:
    """Changes to the source, made together at the end or not at all."""
    def __init__(self): self.files = {}
    def text(self, path): return self.files.get(path) or (ROOT / path).read_text()
    def add(self, path, start, end, new, after=False):
        """Puts `new` before the first `end` that follows `start`."""
        t = self.text(path); i = t.find(start); j = t.find(end, i + len(start)) if i >= 0 else -1
        if j < 0: stop(f"{path} no longer has the place where languages go: {start!r}. Update scripts/add-language.py.")
        j += len(end) if after else 0; self.files[path] = t[:j] + new + t[j:]
    def save(self):
        for path, t in self.files.items():
            (ROOT / path).parent.mkdir(parents=True, exist_ok=True); (ROOT / path).write_text(t)


def add_server(edits, name, entry, id, spoken, title):
    path = "App/Servers.swift"; known = re.search(rf'\.init\(id: {re.escape(swift(name))}, languages: (\[?)([^\]]*)', edits.text(path))
    if not known: edits.add(path, "static let all: [ServerKind] = [", "\n    ]\n", "\n        " + entry)
    elif not known[1]: stop(f"add {id} to the languages of {name} in {path} yourself.")
    elif f"{swift(id)}:" in known[2]: stop(f"{name} serves {id} already.")
    else: edits.files[path] = edits.text(path)[:known.end()] + f", {swift(id)}: {swift(spoken)}" + edits.text(path)[known.end():]
    edits.add("docs/design.md", "| Language | Completion", "\n\n", f"\n| {title} | {name} | | {name} |")


def main():
    a = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    a.add_argument("id", help="its name in nvim-treesitter's list, such as zig or c_sharp")
    a.add_argument("--name", help="as shown in Pluto")
    a.add_argument("--extensions", help="with commas between them")
    a.add_argument("--line-comment"); a.add_argument("--block-comment", nargs=2, metavar=("START", "END"))
    a.add_argument("--indent", type=int); a.add_argument("--tabs", action="store_true")
    a.add_argument("--sample", metavar="FILE", help="a short, correct example, instead of one made from the grammar's tests")
    a.add_argument("--icon", metavar="FILE", help="an SVG, instead of Devicon's")
    a.add_argument("--server", help="its name in Mason's list, or none")
    a.add_argument("--dry-run", action="store_true", help="show what it found without changing anything")
    a.add_argument("--no-check", action="store_true", help="do not build and test at the end")
    o = a.parse_args(); id = o.id
    if not re.fullmatch(r"[a-z][a-z0-9_]*", id): a.error("an id has small letters, digits and _")
    pins = (ROOT / "Grammars/pins.txt").read_text(); there = re.search(rf"^{id} ", pins, re.M)
    if there and (not o.server or o.server == "none"): stop(f"Pluto has {id} already. Use --server to add a server to it.")

    print("Looking it up…", flush=True)
    with ThreadPoolExecutor() as pool:
        archive, github, mason = pool.map(fetch, ["https://codeload.github.com/nvim-treesitter/nvim-treesitter/tar.gz/refs/heads/main", RAW + "github-linguist/linguist/main/lib/linguist/languages.yml", "https://github.com/mason-org/mason-registry/releases/latest/download/registry.json.zip"])
    neovim = {}
    with tarfile.open(fileobj=io.BytesIO(archive)) as t:
        for m in t:
            path = m.name.partition("/")[2]
            if m.isfile() and (path.endswith((".scm", "parsers.lua", "filetypes.lua"))): neovim[path] = t.extractfile(m).read()
    kinds = re.search(rf"^  {id} = \{{([^}}]*)\}}", neovim["plugin/filetypes.lua"].decode(), re.M)
    filetypes = [id] + (re.findall(r"'([^']+)'", kinds[1]) if kinds else [])
    title, entry, main_extensions = linguist(github.decode(), [plain(f) for f in filetypes])
    names = list(dict.fromkeys(plain(n) for n in [*filetypes, title or id, o.name or id, *entry.get("aliases", [])]))
    github_name = title; title = o.name or title or id.replace("_", " ").title()
    with zipfile.ZipFile(io.BytesIO(mason)) as z: registry = json.loads(z.read("registry.json"))
    edits = Edits(); source = edits.text("App/Language.swift"); taken = set(re.findall(r'"([^"]+)"', source[source.index("static let all"):source.index("static func named")].replace('\\"', "")))

    # The server
    choices, chosen, here = servers(registry, set(names)), None, edits.text("App/Servers.swift"); used = [p for p in choices if f"id: {swift(p['name'])}," in here]
    if o.server and o.server != "none":
        chosen = next((p for p in registry if p["name"] == o.server), None) or stop(f"Mason's list has no {o.server}. For {title} it has: {', '.join(p['name'] for p in choices) or 'nothing'}.")
    elif not o.server and (len(choices) == 1 or used): chosen = (used or choices)[0]
    elif not o.server and choices:
        for i, p in enumerate(choices, 1): print(f"  {i}. {p['name']}: {' '.join(p.get('description', '').split()).split('. ')[0][:100]}" + (" (Pluto has it already)" if f"id: {swift(p['name'])}" in here else ""))
        if sys.stdin.isatty():
            answer = input("Which language server? A number, or Return for none: ").strip()
            chosen = choices[int(answer) - 1] if answer.isdigit() and 0 < int(answer) <= len(choices) else None
        else: notes.append(f"There are several servers. Add one with: scripts/add-language.py {id} --server NAME")
    elif not o.server: notes.append("Mason's list has no language server for it.")
    spoken = PROTOCOL.get(id, id); line = f"{chosen['name']}, which Pluto has already" if chosen and chosen in used else server(chosen, id, spoken) if chosen else None
    if there:
        title = re.search(rf'id: "{id}", name: "([^"]*)"', source)[1]; print(f"\n  {line}\n")
        if not o.dry_run: add_server(edits, chosen["name"], line, id, spoken, title); edits.save(); print(f"Added {chosen['name']} to {title}.")
        for n in notes: print("- " + n)
        return

    # The grammar and its queries
    url, revision, location, how = neovims_entry(neovim["lua/nvim-treesitter/parsers.lua"].decode(), id); repo = url.rstrip("/").split("/")[-1]
    for l in pins.splitlines():
        if l.split()[1].split("/")[-1] == repo and l.split()[1:3] != [url, revision]: stop(f"its grammar goes in the same folder as that of {l.split()[0]}, but is another version. Update that line of Grammars/pins.txt first.")
    pin = f"{id} {url} {revision} {location} {how}"; wanted, queries = [id], {}
    while wanted:
        l = wanted.pop()
        if l in queries or (ROOT / "Resources/queries" / l).exists(): continue
        queries[l] = {f"{q}.scm": neovim[p] for q in QUERIES if (p := f"runtime/queries/{l}/{q}.scm") in neovim}
        for q in queries[l].values():
            for m in re.findall(r"^;+\s*inherits\s*:?\s*([\w,() ]+)$", q.decode(), re.M): wanted += [i.strip(" ()") for i in m.split(",")]
    if "highlights.scm" not in queries.get(id, {}): stop(f"Neovim has no colours for {id}.")
    print("Getting the grammar…", flush=True)
    with tempfile.TemporaryDirectory() as work:
        work = Path(work); (work / "pins").write_text(pin + "\n"); run([ROOT / "scripts/fetch-grammars.sh", work / "pins"])
        folder = ROOT / "Grammars/repos" / repo / location
        if not (folder / "src/parser.c").exists(): stop(f"{repo} has no src/parser.c.")
        if (folder / "src/scanner.cc").exists(): stop("its scanner is written in C++, which Pluto does not build.")
        if not re.search(rf"\btree_sitter_{id}\(void\)", (folder / "src/parser.c").read_text(errors="replace")): stop(f"the grammar has no function called tree_sitter_{id}.")
        if not (ROOT / "core/target/release/libpluto_core.a").exists(): run(["cargo", "build", "--release", "--manifest-path", "core/Cargo.toml"])
        grammar = Grammar(id, folder, work)
        # The entry
        about = next((json.loads(f.read_text()) for f in (folder / "tree-sitter.json", ROOT / "Grammars/repos" / repo / "tree-sitter.json") if f.exists()), {})
        types = next((g.get("file-types", []) for g in about.get("grammars", []) if g.get("name") == id), [])
        known = [e.lower() for e in entry.get("extensions", [])]; extensions = [e.lstrip(".") for e in known[:1]] + [t.lstrip(".").lower() for t in types if t not in entry.get("filenames", []) and ("." + t.lstrip(".").lower() in known or not known)]
        extensions += [e.split(".")[-1] for e in known if e.startswith(known[0] + ".") and e.split(".")[-1] not in {*main_extensions, "in"}]
        files = [f for f in entry.get("filenames", []) if f in types or len(entry["filenames"]) <= 4]
        if o.extensions: extensions = [e.strip(" .") for e in o.extensions.split(",")]
        extensions = list(dict.fromkeys(e for e in extensions if "." not in e))
        for e in [e for e in extensions + files if e in taken]: notes.append(f"{e} belongs to another language in Pluto, so it was left out.")
        extensions, files = [e for e in extensions if e not in taken], [f for f in files if f not in taken]
        if not extensions and not files: stop("no list says which files are written in it. Give --extensions.")
        if o.sample:
            sample = Path(o.sample).read_text()
            if not grammar.read([sample])[0]: stop(f"the grammar finds a mistake in {o.sample}.")
        else: sample = example(grammar, folder, ROOT / "Grammars/repos" / repo) or small_file(grammar, ROOT / "Grammars/repos" / repo, github_name, extensions)
        if not sample: stop("there is no good example in the grammar's tests or GitHub's samples. Write a short one and give it with --sample.")

    aliases = [x for x in dict.fromkeys(x.lower() for x in [*filetypes[1:], *entry.get("aliases", []), title]) if x not in taken and x not in extensions and x != id and " " not in x]
    comment, block, tabs, indent = comments(filetypes[1] if len(filetypes) > 1 and id not in ("bash",) else {"bash": "sh"}.get(id, id))
    comment, block, tabs, indent = o.line_comment or comment, tuple(o.block_comment) if o.block_comment else block, o.tabs or tabs, o.indent or indent
    if not comment and not block: notes.append("Neovim does not say how its comments look, so ⌘/ does nothing. Give --line-comment or --block-comment.")
    new = f".init(id: {swift(id)}, name: {swift(title)}, extensions: {strings(extensions)}"
    if files: new += f", filenames: {strings(files)}"
    if aliases: new += f", aliases: {strings(aliases)}"
    new += f", builtIn: tree_sitter_{id}()"
    if comment: new += f", lineComment: {swift(comment)}"
    if block: new += f", blockComment: ({swift(block[0])}, {swift(block[1])})"
    if entry.get("type") == "prose": new += ", prose: true"
    if tabs: new += ", tabs: true"
    if indent != 4: new += f", indent: {indent}"
    new += ', pairs: "(){}[]\\"\\"\'\'"),'
    logo, tint = icon(names, o.icon)
    style = edits.text("App/Style.swift"); mapped = lambda k: f"{swift(k)}: " in style[style.index("let logos:"):style.index("let symbols:")]
    ends, whole = [e for e in extensions if not mapped(e)], [f for f in files if not mapped(f)]
    if not logo and (ends or whole): notes.append("Devicon has no logo for it, so its files get a plain symbol. Give one with --icon.")

    print(f"\n{pin}\n{new}\n{line or 'No language server'}\nQueries: {', '.join(queries)}. Icon: {'yes' if logo else 'none'}.\nExample:\n" + "".join("  " + l + "\n" for l in sample.splitlines()))
    if o.dry_run:
        for n in notes: print("- " + n)
        return

    scanner = "true" if (folder / "src/scanner.c").exists() else "false"
    edits.files["Grammars/pins.txt"] = pins.rstrip("\n") + "\n" + pin + "\n"
    edits.add("Package.swift", "let grammars:", "\n]\n", f'\n    ("{id}", "{os.path.normpath(repo + "/" + location)}", {scanner}),')
    edits.files["Grammars/include/grammars.h"] = edits.text("Grammars/include/grammars.h").rstrip("\n") + f"\nconst TSLanguage *tree_sitter_{id}(void);\n"
    edits.add("App/Language.swift", "static let all: [Language] = [", "\n    ]\n", "\n        " + new)
    edits.add("App/Grammars.swift", "static let samples:", "\n    ]\n", f"\n        {swift(id)}: {swift(sample)},")
    if logo and (ends or whole):
        icon_name = id
        while (ROOT / f"Resources/icons/{icon_name}.svg").exists(): icon_name += "-language"
        edits.files[f"Resources/icons/{icon_name}.svg"] = logo
        if ends: edits.add("App/Style.swift", "let logos: [String: String] = [", "\n    ]\n", "\n        " + " ".join(f"{swift(e)}: {swift(icon_name)}," for e in ends))
        if whole: edits.add("App/Style.swift", "let names: [String: String] = [", "]\n", "".join(f", {swift(f)}: {swift(icon_name)}" for f in whole))
        if tint: edits.add("App/Style.swift", "let tints: [String: NSColor] = [", "]\n", f", {swift(icon_name)}: {tint}")
    if line: add_server(edits, chosen["name"], line, id, spoken, title)
    edits.add("README.md", "- Rust, Go,", ", LaTeX and Typst", f", {title}")
    edits.add("docs/design.md", "## Languages\n\nRust,", ".\n", f", {title}")
    for l, all in queries.items():
        (ROOT / "Resources/queries" / l).mkdir(parents=True)
        for f, q in all.items(): (ROOT / "Resources/queries" / l / f).write_bytes(q)
    edits.save(); print(f"Added {title}.")
    if not o.no_check:
        print("Building it and checking the grammar the way an update does…", flush=True)
        run(["cargo", "build", "--release", "--quiet", "--manifest-path", "core/Cargo.toml"])
        with tempfile.TemporaryDirectory() as t:
            out = run(["swift", "test", "--filter", "AppTests/(testDownloadingGrammars|testEveryLanguageColours)$"], env={**os.environ, "PLUTO_GRAMMARS": "local", "PLUTO_GRAMMAR": id, "PLUTO_DOWNLOADS": t})
            if f"DBG {id} fine" not in out: stop("the check did not run:\n" + out[-2000:])
        print("It works.")
    print("\nTo look at:" if notes else "", *("- " + n for n in notes), sep="\n")
    print("Next: scripts/test.sh, then scripts/build-app.sh, and open a file. `git diff` shows what changed.")


if __name__ == "__main__":
    main()
