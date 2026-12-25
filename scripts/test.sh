#!/bin/sh
# Runs every test: the core, the text view and the app, the app's in several processes at once (PLUTO_WORKERS, usually 4).
set -u
cd "$(dirname "$0")/.."
out=$(mktemp -d); trap 'rm -r "$out"' EXIT
cargo build --release --quiet --manifest-path core/Cargo.toml || exit 1
# Without this stop, the tests would run on whatever was built last.
swift build --build-tests > "$out/build" 2>&1 || { grep -E 'error:' "$out/build" | sort -u || tail -40 "$out/build"; echo "app: did not build"; exit 1; }
# The languages and icons that the tests use. Only what changed in languages.json is downloaded again.
bin=$(swift build --show-bin-path)
"$bin/LanguageTool" icons languages.json build/icons & icons=$!
"$bin/Pluto" --install-grammars languages.json build/grammars || { echo "grammars: could not be installed"; exit 1; }
wait $icons || exit 1
cargo test --quiet --manifest-path core/Cargo.toml > "$out/core" 2>&1 & core=$!
(cd Packages/CodeEditTextView && swift test) > "$out/text" 2>&1 & text=$!
swift test --skip-build --parallel --num-workers "${PLUTO_WORKERS:-4}" --xunit-output "$out/app.xml" > "$out/app" 2>&1 & app=$!
bad=0
for t in core:$core text:$text app:$app; do
  if wait "${t#*:}"; then echo "${t%%:*}: passed"; else bad=1; echo "${t%%:*}: FAILED"; grep -E 'error:|atal error|panicked|^test .*FAILED' "$out/${t%%:*}" | sort -u | cut -c1-500 | head -60; fi
done
grep -hoE 'Executed [0-9]+ tests|test result: ok. [1-9][0-9]* passed|\[[0-9]+/[0-9]+\] Testing' "$out/core" "$out/text" "$out/app" | sort -u | tail -4
exit $bad
