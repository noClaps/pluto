#!/usr/bin/env python3
"""Brings Grammars/pins.txt and Resources/queries up to nvim-treesitter's current list, and downloads the new grammars.

    scripts/update-grammars.py

A grammar and its queries belong together, so both change at once. Run scripts/test.sh afterwards.
"""
import os, re
from pathlib import Path

from neovim import LIST, ROOT, entry, queries_for, read_archive, run, stop


def main():
    files, path = read_archive(), ROOT / "Grammars/pins.txt"; lua, old = files[LIST].decode(), path.read_text().splitlines()
    new = [" ".join([id := line.split()[0], *entry(lua, id)]) for line in old]
    changed = [n.split()[0] for o, n in zip(old, new) if o != n]
    # Every folder that Pluto has, except those that only Pluto uses.
    ours, queries = {p.name for p in (ROOT / "Resources/queries").iterdir() if p.is_dir()}, {}
    for l in ours: queries.update(queries_for(files, l))
    for l, found in queries.items():
        folder = ROOT / "Resources/queries" / l
        if l in ours and not found and any(folder.glob("*.scm")): stop(f"Neovim no longer has queries for {l}.")
        folder.mkdir(exist_ok=True); before = {p.name: p.read_bytes() for p in folder.glob("*.scm") if p.stem in ("highlights", "injections", "folds", "locals")}
        if before == found: continue
        for name in before.keys() - found.keys(): (folder / name).unlink()
        for name, q in found.items(): (folder / name).write_bytes(q)
        changed.append(f"{l} queries")
    if not changed: print("Everything is current."); return
    path.write_text("\n".join(new) + "\n"); run([ROOT / "scripts/fetch-grammars.sh"])
    # A grammar can move to another folder, or gain or lose its scanner.
    package = ROOT / "Package.swift"; text = package.read_text()
    for line in new:
        id, url, _, location, _ = line.split(); place = os.path.normpath(url.rstrip("/").split("/")[-1] + "/" + location); folder = ROOT / "Grammars/repos" / place
        if not (folder / "src/parser.c").exists(): stop(f"the grammar of {id} has no src/parser.c any more.")
        if (folder / "src/scanner.cc").exists(): stop(f"the scanner of {id} is written in C++ now, which Pluto does not build.")
        text, n = re.subn(rf'\("{id}",\s*"[^"]*",\s*(true|false)\)', f'("{id}", "{place}", {str((folder / "src/scanner.c").exists()).lower()})', text)
        if n != 1: stop(f"Package.swift has no line for {id}.")
    package.write_text(text); print("Updated " + ", ".join(changed) + ".")


if __name__ == "__main__":
    main()
