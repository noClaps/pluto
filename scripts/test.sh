#!/bin/sh
# Runs every test: the core, the text view and the app, several of the app's at once (PLUTO_WORKERS, usually 4).
set -u
cd "$(dirname "$0")/.."
out=$(mktemp -d); trap 'rm -r "$out"' EXIT
cargo build --release --quiet || exit 1
# Without this stop, the tests would run on whatever was built last.
swift build --build-tests > "$out/build" 2>&1 || { grep -E 'error:' "$out/build" | sort -u || tail -40 "$out/build"; echo "app: did not build"; exit 1; }
# The languages and icons that the tests use. Only what changed in languages.json is downloaded again.
bin=$(swift build --show-bin-path)
"$bin/LanguageTool" icons languages.json build/icons & icons=$!
"$bin/Pluto" --install-grammars languages.json build/grammars || { echo "grammars: could not be installed"; exit 1; }
wait $icons || exit 1

# Each test of the app gets a process of its own, so that none can change what another one finds. `swift test` would run
# them all in one. For a few tests, `swift test --filter AppTests/testGit` is handy.
developer=$(xcode-select -p)
frameworks=$developer/Library/Developer/Frameworks libraries=$developer/Library/Developer/usr/lib
if [ -d "$developer/Platforms" ]; then  # Xcode, instead of the Command Line Tools
    platform=$developer/Platforms/MacOSX.platform/Developer
    frameworks=$platform/Library/Frameworks libraries=$platform/usr/lib
fi
helper=$(dirname "$(xcrun --find swift)")/../libexec/swift/pm/swiftpm-testing-helper
program=$bin/PlutoTests.xctest/Contents/MacOS/PlutoTests
export out frameworks libraries helper program
cat > "$out/run" <<'END'
DYLD_FRAMEWORK_PATH=$frameworks DYLD_LIBRARY_PATH=$libraries exec "$helper" --test-bundle-path "$program" "$program" --testing-library swift-testing "$@"
END
cat > "$out/one" <<'END'
name=${1#*.}; name=${name%()}
log=$out/tests/$(echo "$name" | tr / .)
sh "$out/run" --filter "$name\\(" > "$log" 2>&1
status=$?
if [ $status != 0 ] || ! grep -q 'Test run with 1 test ' "$log"; then
    echo "$name: error: failed with status $status"
    grep -A 4 -E '✘ Test .* recorded|atal error' "$log" || tail -5 "$log"
fi
END
app_tests() {
    mkdir "$out/tests"
    sh "$out/run" --list-tests | grep '^PlutoTests\.' > "$out/list"
    xargs -P "${PLUTO_WORKERS:-4}" -n 1 sh "$out/one" < "$out/list" || return 1
    passed=$(cat "$out"/tests/* | grep -c '^✔ Test .*() passed')
    skipped=$(cat "$out"/tests/* | grep -c '^➜ Test .*() was cancelled')
    echo "$passed app tests passed, $skipped skipped"
    # So that a test that never ran counts as failed too.
    [ "$passed" -gt 0 ] && [ "$((passed + skipped))" -eq "$(wc -l < "$out/list")" ]
}
cargo test --quiet > "$out/core" 2>&1 & core=$!
(cd Packages/CodeEditTextView && swift test) > "$out/text" 2>&1 & text=$!
app_tests > "$out/app" 2>&1 & app=$!
bad=0
for t in core:$core text:$text app:$app; do
  if wait "${t#*:}"; then echo "${t%%:*}: passed"; else bad=1; echo "${t%%:*}: FAILED"; grep -E 'error:|atal error|✘ Test .* recorded|^↳|panicked|^test .*FAILED' "$out/${t%%:*}" | cut -c1-500 | head -60; fi
done
grep -hoE 'Test run with [1-9][0-9]* tests.* passed|test result: ok. [1-9][0-9]* passed|[0-9]+ app tests passed.*' "$out/core" "$out/text" "$out/app"
exit $bad
