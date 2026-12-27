#!/bin/bash

# The checks a change must pass. GitHub runs this same script on every pull request.
#
#   scripts/check.sh               everything
#   scripts/check.sh shell         file style and shell lint
#   scripts/check.sh swift         Swift lint
#   scripts/check.sh tests         script and app tests
#
# A missing lint tool is skipped with a note. With --require-tools (used on GitHub
# and by the pre-push hook) it fails.
#   brew install shellcheck swiftlint

set -uo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 1

PART=all
REQUIRE=false
for arg in "$@"; do
    case "$arg" in
        all|shell|swift|tests) PART="$arg" ;;
        --require-tools) REQUIRE=true ;;
        -h|--help) awk 'NR >= 3 && /^#/ { sub(/^# ?/, ""); print; next } NR >= 3 { exit }' "$0"; exit 0 ;;
        *) echo "Unknown option: $arg"; exit 1 ;;
    esac
done

FAILED=""
pass() { echo "✅ $1"; }
fail() { echo "❌ $1"; FAILED="$FAILED $1,"; }
missing() {
    if [ "$REQUIRE" = true ]; then fail "$1 is not installed"; else echo "⚠️  $1 is not installed: skipped (brew install $1)"; fi
}
wanted() { [ "$PART" = all ] || [ "$PART" = "$1" ]; }

shell_files() { git ls-files '*.sh' bin .githooks; }

check_style() {
    local found
    found="$(git grep -nI -e '[[:blank:]]$' -e "$(printf '\t')" -- '*.sh' '*.swift' '*.py' '*.js' '*.yml' bin .githooks)"
    if [ -n "$found" ]; then echo "$found"; fail "style: trailing spaces or tabs"; else pass "style"; fi
}

check_shell() {
    local file bad=false
    while IFS= read -r file; do bash -n "$file" || bad=true; done < <(shell_files)
    [ "$bad" = false ] && pass "shell syntax" || fail "shell syntax"
    command -v shellcheck >/dev/null 2>&1 || { missing shellcheck; return; }
    # shellcheck disable=SC2046  # file names in this repository have no spaces
    shellcheck --severity=warning $(shell_files) && pass "shellcheck" || fail "shellcheck"
}

check_swift() {
    command -v swiftlint >/dev/null 2>&1 || { missing swiftlint; return; }
    swiftlint lint --strict --quiet && pass "swiftlint" || fail "swiftlint"
}

# The test classes run side by side, so the script tests take as long as the slowest one.
check_tests() {
    local logs name pids="" names="" bad=false i=1
    logs="$(mktemp -d)"
    for name in $(sed -n 's/^class \([A-Za-z]*\)(unittest.TestCase).*/\1/p' tests/test_buildbroom.py); do
        (cd tests && python3 -B -m unittest "test_buildbroom.$name") > "$logs/$name" 2>&1 &
        pids="$pids $!"; names="$names $name"
    done
    for name in $pids; do
        wait "$name" || { bad=true; cat "$logs/$(echo "$names" | awk -v n="$i" '{ print $n }')"; }
        i=$((i + 1))
    done
    echo "Script tests: $(cat "$logs"/* | awk '/^Ran / { n += $2 } END { print n + 0 }')"
    rm -rf "$logs"
    [ -n "$pids" ] && [ "$bad" = false ] && pass "script tests" || fail "script tests"
    (cd app && swift test) && pass "app tests" || fail "app tests"
}

wanted shell && { check_style; check_shell; }
wanted swift && check_swift
wanted tests && check_tests

echo
if [ -n "$FAILED" ]; then echo "Failed:${FAILED%,}"; exit 1; fi
echo "All checks passed."
