#!/bin/bash
# For GitHub's slow virtual Macs: runs the tests, and then those that failed once more, by themselves. Takes the options of test.sh.
# A test that passes alone was only too slow. One that fails again is a failure, and so is a crash or a build that fails.
set -uo pipefail
cd "$(dirname "$0")/.."
log="${RUNNER_TEMP:-$(mktemp -d)}/test.log"
again="$log.again"

# Every process below one.
below() { for child in $(pgrep -P "$1"); do echo "$child"; below "$child"; done; }

# A test that hangs says nothing until GitHub stops the job, and its last lines are lost. After ten quiet minutes this shows where
# the tests are and ends them. Only processes that this script started.
watch_for_a_hang() {
  while sleep "${HANG_CHECK:-30}"; do
    [ $(($(date +%s) - $(stat -f %m "$log"* | sort -n | tail -1))) -ge "${HANG_AFTER:-600}" ] || continue
    for pid in $(below $$); do
      case "$(ps -o comm= -p "$pid")" in *xctest | *swiftpm-testing-helper) ;; *) continue ;; esac
      echo "The tests hang. Process $pid:" | tee "$log.hung"
      { sample "$pid" 3 -mayDie -file "$log.sample" || sudo -n sample "$pid" 3 -mayDie -file "$log.sample"; } > /dev/null 2>&1
      sed '/^Binary Images/,$d' "$log.sample" 2> /dev/null | head -600
      kill -9 "$pid"
    done
  done
}

rm -f "$log.hung"
: > "$log"
watch_for_a_hang &
watcher=$!
trap 'kill "$watcher" 2> /dev/null' EXIT

scripts/test.sh "$@" 2>&1 | tee "$log" && exit 0
[ ! -f "$log.hung" ] || { echo "A test hung, so nothing is tried again. Where it was is above." >&2; exit 1; }

fail() { echo "$1" >&2; exit 1; }
grep -qE "Fatal error|unexpected signal|Restarting after unexpected exit|error: fatalError" "$log" && fail "A test crashed, so nothing is tried again."

# XCTest: '-[Module.Class test]'. Swift Testing: a function, or a name in quotes, which cannot be looked up.
names=$({
  sed -nE "s/.*Test Case '-\[[A-Za-z0-9_]+\.([A-Za-z0-9_]+) ([A-Za-z0-9_]+)\]' failed .*/\1\/\2/p" "$log"
  sed -nE 's/.*✘ Test ([A-Za-z0-9_]+)\(.*\).* failed after .*/\1/p' "$log"
} | sort -u)
grep -qE '✘ Test "' "$log" && fail "A test with a name in quotes failed. It cannot be tried again by its name."
[ -n "$names" ] || fail "No single test failed, so there is nothing to try again."
# What is really broken fails again. This only saves the time.
[ "$(wc -l <<< "$names")" -le 20 ] || fail "More than 20 tests failed. That is not only a slow machine."

for name in $names; do
  echo "Again, by itself: $name"
  scripts/test.sh --skip-build --filter "$name(\(|\$)" 2>&1 | tee "$again" || fail "Failed twice: $name"
  # A filter that finds nothing passes too.
  grep -qE "Test Case '-\[[A-Za-z0-9_]+\.${name/\// }\]' passed|✔ Test $name\(.* passed after" "$again" || fail "Did not run again: $name"
done
if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  { echo '### Failed at first and passed by themselves'; printf -- '- %s\n' $names; } >> "$GITHUB_STEP_SUMMARY"
fi
