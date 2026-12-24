#!/bin/zsh
# Downloads the grammars listed in Grammars/pins.txt, at the versions Neovim's queries were written for.
set -eu
cd "${0:h}/../Grammars"
typeset -A done_urls
mkdir -p repos
while read -r name url rev loc how; do
  dir="repos/${url:t}"
  [[ -n "${done_urls[$dir]:-}" ]] && continue
  done_urls[$dir]=1
  [[ -f "$dir/.rev" && "$(<$dir/.rev)" == "$rev" ]] && continue
  ( git init -q "$dir"; git -C "$dir" fetch -q --depth 1 "$url" "$rev"; git -C "$dir" checkout -q -f FETCH_HEAD; print -r -- "$rev" > "$dir/.rev"; echo "fetched $name" ) &
done < pins.txt
wait
# Some grammars ship without their generated parser.
grep ' generate$' pins.txt | while read -r name url rest; do
  dir="repos/${url:t}"
  [[ -f "$dir/src/parser.c" ]] || ( cd "$dir" && tree-sitter generate --js-runtime native )
done
