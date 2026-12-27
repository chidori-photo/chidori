#!/usr/bin/env bash
# Tests for scripts/with-temporary-home.sh, and that the tests, the red-first
# check and the benchmarks run in it, with a fake `swift`. They look at nothing
# in the real home. Usage: scripts/tests/with-temporary-home.test.sh
set -euo pipefail
# shellcheck source=scripts/tests/git-environment.sh
. "$(dirname "$0")/git-environment.sh"

root="$(cd "$(dirname "$0")/../.." && pwd)"
wrapper="$root/scripts/with-temporary-home.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export WORK="$work" CHIDORI_SLOT_DIR="$work/slots"
unset CFFIXED_USER_HOME
failures=0

mkdir "$work/bin" "$work/products"
# note PART — how that part sees its home. The real Library and Trash are only asked
# whether they may be changed.
cat > "$work/bin/note" <<'SH'
#!/usr/bin/env bash
home="${CFFIXED_USER_HOME:-}"
printf '%s\n' "$home" > "$WORK/$1.home"
if [[ -n "$home" && -d "$home" ]]; then
  if [[ -z "$(ls -A "$home")" ]]; then touch "$WORK/$1.empty"; fi
  mkdir -p "$home/Library/Preferences"
  touch "$home/Library/Preferences/left-behind"
fi
real="$(eval "cd ~$(id -un) && pwd -P")"
if [[ ! -w "$real/Library" && ! -w "$real/.Trash" ]]; then touch "$WORK/$1.locked"; fi
SH
# The build notes its home, and so do the tests and the benchmark. With HANG the
# tests go on until they are stopped.
cat > "$work/bin/swift" <<'SH'
#!/usr/bin/env bash
if [[ "$*" == *--show-bin-path* ]]; then echo "$WORK/products"; exit 0; fi
note "$1"
if [[ "$1" != test ]]; then exit 0; fi
if [[ -n "${HANG:-}" ]]; then exec sleep 300; fi
echo "◇ Test run started."
echo "✘ Test run with 1 test in 0 suites failed after 0.001 seconds with 1 issue."
exit 1
SH
cat > "$work/products/SomeBench" <<'SH'
#!/usr/bin/env bash
note bench
echo "$*" > "$WORK/bench.arguments"
exit 3
SH
chmod +x "$work/bin/note" "$work/bin/swift" "$work/products/SomeBench"
# Hosted Linux has no sandbox, and no Library to protect.
sandbox=yes
if ! command -v sandbox-exec >/dev/null; then
  sandbox=no
  cat > "$work/bin/sandbox-exec" <<'SH'
#!/usr/bin/env bash
while [[ "$1" == -* ]]; do shift 2; done
exec "$@"
SH
  chmod +x "$work/bin/sandbox-exec"
  echo "skipped: whether the real Library is locked, because there is no sandbox-exec here"
fi
export PATH="$work/bin:$PATH"

check() {
  if "${@:2}"; then echo "ok: $1"; else echo "FAILED: $1"; failures=$((failures + 1)); fi
}
reset() { rm -f "$work"/*.home "$work"/*.empty "$work"/*.locked; }
# in_temporary_home PART NAME
in_temporary_home() {
  local home
  home=$(cat "$work/$1.home" 2>/dev/null || true)
  check "$2: it gets an empty home folder of its own" test -n "$home" -a -e "$work/$1.empty"
  check "$2: the folder is gone afterwards" test -n "$home" -a ! -e "$home"
  if [[ $sandbox == yes ]]; then
    check "$2: it can't change the real Library or Trash" test -e "$work/$1.locked"
  fi
}
builds_as_usual() {
  check "$1: the build keeps its caches" test "$(cat "$work/build.home" 2>&1)" = ""
}

status=0
bash "$wrapper" bash -c 'note direct; exit 7' 2>/dev/null || status=$?
in_temporary_home direct "a command that fails"
check "the exit status is the command's" test "$status" -eq 7

# macOS plays its alert sound for a key that nothing in a window takes. Asks for the service
# that plays it, and makes no sound.
if [[ $sandbox == yes ]]; then
  cat > "$work/sound.c" <<'C'
#include <servers/bootstrap.h>
int main(void) {
  mach_port_t port;
  return bootstrap_look_up(bootstrap_port, "com.apple.audio.SystemSoundServer-OSX", &port) != 0;
}
C
  cc -o "$work/bin/can-play-sounds" "$work/sound.c"
  # Otherwise the next one would also pass if macOS had renamed the service.
  check "sounds can be played outside" can-play-sounds
  check "a command can't play alert sounds" test "$(bash "$wrapper" can-play-sounds && echo yes || echo no)" = no
fi

reset
CHIDORI_SLOT=held bash "$root/scripts/run-tests.sh" >/dev/null 2>&1 || true
in_temporary_home test "just test"
builds_as_usual "just test"

reset
status=0
HANG=yes GITHUB_ACTIONS='' CHIDORI_SLOT='' bash "$root/scripts/slot.sh" 3 \
  bash "$root/scripts/run-tests.sh" >/dev/null 2>"$work/errors" || status=$?
check "tests that hang are stopped" test "$status" -eq 124
in_temporary_home test "tests stopped by the time limit"

reset
git init --quiet --initial-branch=main "$work/repo"
(
  cd "$work/repo"
  git config user.name test
  git config user.email test@example.invalid
  git config commit.gpgsign false
  git commit --quiet --allow-empty -m "feat: base"
  git checkout --quiet -b topic
  mkdir -p Tests/AppTests
  echo "@Test func works() {}" > Tests/AppTests/NewTests.swift
  git add .
  git commit --quiet -m "test: specify it"
  bash "$root/scripts/red-first.sh" main >/dev/null 2>&1
) || true
in_temporary_home test "red-first"
builds_as_usual "red-first"
# An older first commit has no guard, so nothing else would notice a difference.
profile() { sed -n '/(version 1)/,/cfprefsd/p' "$root/scripts/$1"; }
check "red-first closes the same as the others" \
  test -n "$(profile red-first.sh)" -a "$(profile red-first.sh)" = "$(profile with-temporary-home.sh)"

reset
status=0
bash "$root/scripts/run-bench.sh" SomeBench --scratch-path elsewhere >/dev/null 2>&1 || status=$?
in_temporary_home bench "a benchmark"
builds_as_usual "a benchmark"
check "a benchmark's exit status is kept" test "$status" -eq 3
# A recipe that runs one itself would find the real home.
check "every benchmark recipe uses run-bench.sh" \
  test "$(grep -c '^bench-' "$root/Justfile")" -eq "$(grep -c -- '--all 3600 bash scripts/run-bench.sh ' "$root/Justfile")"

exit $((failures > 0))
