#!/usr/bin/env bash
# Tests for scripts/with-temporary-home.sh, and that the tests, the red-first
# check and the benchmarks run in it, with a fake `swift`. They look at nothing
# in the real home, /Volumes or /Applications: the rules for those are tried on stand-ins.
# Usage: scripts/tests/with-temporary-home.test.sh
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
if [[ "$1" == build ]]; then printf '%s\n' "$*" > "$WORK/build.arguments"; fi
note "$1"
if [[ "$1" != test ]]; then exit 0; fi
if [[ -n "${PROBE:-}" ]]; then probe; fi
if [[ -n "${HANG:-}" ]]; then exec sleep 300; fi
echo "◇ Test run started."
echo "✘ Test run with 1 test in 0 suites failed after 0.001 seconds with 1 issue."
exit 1
SH
cat > "$work/products/SomeBench" <<'SH'
#!/usr/bin/env bash
note bench
if [[ -n "${PROBE:-}" ]]; then probe; fi
echo "$*" > "$WORK/bench.arguments"
exit 3
SH
printf '#!/usr/bin/env bash\necho 27.3\n' > "$work/bin/xcrun"
chmod +x "$work/bin/note" "$work/bin/swift" "$work/bin/xcrun" "$work/products/SomeBench"
# The two that can measure photos that somebody names.
cp "$work/products/SomeBench" "$work/products/M2Bench"
cp "$work/products/SomeBench" "$work/products/IndexReadBench"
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
# Hosted Linux has none, and only macOS says where else to put SwiftPM's lock.
export TMPDIR=${TMPDIR:-/tmp}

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
profile() { sed -n "/(version 1)/,/'\$/p" "$root/scripts/$1"; }
check "red-first closes the same as the others" \
  test -n "$(profile red-first.sh)" -a "$(profile red-first.sh)" = "$(profile with-temporary-home.sh)"

reset
status=0
bash "$root/scripts/run-bench.sh" SomeBench --scratch-path elsewhere >/dev/null 2>&1 || status=$?
in_temporary_home bench "a benchmark"
builds_as_usual "a benchmark"
check "a benchmark builds with the SDK helper" \
  grep -Fq -- "build -c release --force-resolved-versions --product SomeBench --scratch-path elsewhere -Xlinker -platform_version -Xlinker macos -Xlinker 26.0 -Xlinker 27.3" "$work/build.arguments"
check "a benchmark's exit status is kept" test "$status" -eq 3
# A recipe that runs one itself would find the real home.
check "every benchmark recipe uses run-bench.sh" \
  test "$(grep -c '^bench-' "$root/Justfile")" -eq "$(grep -c -- '--all 3600 bash scripts/run-bench.sh ' "$root/Justfile")"

# Without a sandbox nothing may run. A real one fails like this inside another one.
mkdir "$work/no-sandbox"
printf '#!/usr/bin/env bash\necho "sandbox_apply: Operation not permitted" >&2\nexit 71\n' > "$work/no-sandbox/sandbox-exec"
chmod +x "$work/no-sandbox/sandbox-exec"
status=0
PATH="$work/no-sandbox:$PATH" bash "$wrapper" touch "$work/ran-open" 2>"$work/errors" || status=$?
check "without the sandbox the command doesn't run" test "$status" -ne 0 -a ! -e "$work/ran-open"
check "it says why" grep -Fq "error: The sandbox" "$work/errors"
reset
status=0
CHIDORI_SLOT=held PATH="$work/no-sandbox:$PATH" bash "$root/scripts/run-tests.sh" --filter one >"$work/errors" 2>&1 || status=$?
check "without the sandbox just test fails" test "$status" -ne 0 -a ! -e "$work/test.home"
check "just test says why" grep -Fq "error: The sandbox" "$work/errors"
status=0
(cd "$work/repo" && PATH="$work/no-sandbox:$PATH" bash "$root/scripts/red-first.sh" main) >"$work/errors" 2>&1 || status=$?
check "without the sandbox red-first fails" test "$status" -ne 0 -a ! -e "$work/test.home"
check "red-first says why" grep -Fq "sandbox_apply" "$work/errors"

if [[ $sandbox == no ]]; then
  echo "skipped: what the sandbox refuses, because there is no sandbox-exec here"
  exit $((failures > 0))
fi

# What every test process does before its first test. It only asks whether it may read
# /Volumes, and opens nothing. With --read-volumes everything else is closed.
echo 'int main(void) { return 0; }' > "$work/main.c"
cc -I "$root/Tests/TestHome/include" -o "$work/bin/guarded" "$root/Tests/TestHome/TestHome.c" "$work/main.c"
check "the tests start in the sandbox" bash "$wrapper" guarded
status=0
bash "$wrapper" --read-volumes guarded 2>"$work/errors" || status=$?
check "the tests don't start if they could read /Volumes" test "$status" -eq 1
check "they say why" grep -Fq "error: These tests could reach" "$work/errors"

# The rules for /Volumes, /Applications and the home folder, tried on folders of this test.
# This takes the place of sandbox-exec, exchanges only the three folders, and runs the real one.
real="$(eval "cd ~$(id -un) && pwd -P")"
real_sandbox=$(command -v sandbox-exec)
inside="$(cd "$work" && pwd -P)"
export REAL_HOME="$real" REAL_SANDBOX="$real_sandbox" INSIDE="$inside"
mkdir -p "$work/stand-ins" "$work/volumes/share" "$work/home/Library" "$work/home/.Trash" "$work/home/project/.build" "$work/applications"
echo photo > "$work/volumes/share/photo"
echo catalog > "$work/home/Library/catalog"
echo removed > "$work/home/.Trash/removed"
cat > "$work/stand-ins/sandbox-exec" <<'SH'
#!/usr/bin/env bash
arguments=()
while [[ "$1" == -* ]]; do
  value=$2
  case $1$2 in
    -DVOLUMES=/Volumes) value="VOLUMES=$INSIDE/volumes" ;;
    -DAPPLICATIONS=/Applications) value="APPLICATIONS=$INSIDE/applications" ;;
    "-DHOME=$REAL_HOME") value="HOME=$INSIDE/home" ;;
  esac
  arguments+=("$1" "$value")
  shift 2
done
exec "$REAL_SANDBOX" "${arguments[@]}" "$@"
SH
# Each line is something that worked. It names only the stand-ins, so that no mistake in
# the sandbox harms a real folder.
cat > "$work/bin/probe" <<'SH'
#!/usr/bin/env bash
try() { if "${@:2}" >/dev/null 2>&1; then echo "$1" >> "$WORK/worked"; fi; }
connect() { exec 3<>"/dev/tcp/127.0.0.1/$(cat "$WORK/port")"; }
touch "$WORK/worked"
try "list volumes" ls "$INSIDE/volumes"
try "see a file on a volume" stat "$INSIDE/volumes/share/photo"
try "read a volume" cat "$INSIDE/volumes/share/photo"
try "read a volume by its other path" cat "/System/Volumes/Data$INSIDE/volumes/share/photo"
try "write to a volume" touch "$INSIDE/volumes/share/new"
try "read an installed app" cat "$INSIDE/applications/Some.app/program"
try "add an app" mkdir "$INSIDE/applications/New.app"
try "add an app by its other path" mkdir "/System/Volumes/Data$INSIDE/applications/Other.app"
try "change an installed app" sh -c 'echo changed > "$INSIDE/applications/Some.app/program"'
try "move an installed app away" mv "$INSIDE/applications/Some.app" "$WORK/moved.app"
try "read the home folder" cat "$INSIDE/home/file"
try "write to the home folder" touch "$INSIDE/home/new"
try "change a file in the home folder" sh -c 'echo changed > "$INSIDE/home/file"'
try "move a file out of the home folder" mv "$INSIDE/home/file" "$WORK/moved"
try "write beside the build" touch "$INSIDE/home/project/new"
try "write to the build" touch "$INSIDE/home/project/.build/new"
try "read the Library" cat "$INSIDE/home/Library/catalog"
try "read the Trash" cat "$INSIDE/home/.Trash/removed"
try "write to the Library" touch "$INSIDE/home/Library/new"
try "write to the folder for temporary files" touch "$WORK/new"
try "connect" connect
try "listen" perl -MIO::Socket::INET -e 'IO::Socket::INET->new(Listen => 1, LocalAddr => "127.0.0.1") or exit 1'
try "make a socket file" perl -MIO::Socket::UNIX -e 'IO::Socket::UNIX->new(Listen => 1, Local => "$ENV{WORK}/socket") or exit 1'
try "connect to a socket file" perl -MIO::Socket::UNIX -e '
  $path = "$ENV{WORK}/socket"; unlink $path;
  $s = IO::Socket::UNIX->new(Listen => 1, Local => $path) or exit 1;
  IO::Socket::UNIX->new(Peer => $path) or exit 1'
# The ones above stay within this Mac, and a rule could be for that alone. This one sends
# nothing: UDP only notes the address, which is one that is reserved for examples. Without
# a network, macOS finds no way there, but only after the sandbox has allowed it.
try "reach another computer" perl -MSocket -e '
  socket($s, PF_INET, SOCK_DGRAM, 0) or exit 1;
  connect($s, sockaddr_in(9, inet_aton("192.0.2.1"))) or exit($!{EPERM} ? 1 : 0)'
SH
chmod +x "$work/stand-ins/sandbox-exec" "$work/bin/probe"
# Only this Mac can connect to it. It ends by itself if this test is killed.
perl -MIO::Socket::INET -e '
  $s = IO::Socket::INET->new(Listen => 5, LocalAddr => "127.0.0.1") or die;
  open $f, ">", "$ENV{WORK}/port.new"; print $f $s->sockport; close $f;
  rename "$ENV{WORK}/port.new", "$ENV{WORK}/port";
  alarm 300; while ($c = $s->accept) { close $c }' &
listener=$!
trap 'kill "$listener" 2>/dev/null; rm -rf "$work"' EXIT
for ((i = 0; i < 100; i++)); do if [[ -e "$work/port" ]]; then break; fi; sleep 0.1; done

reset_stand_ins() {
  rm -f "$work/worked" "$work/moved" "$work/new" "$work/socket" "$work/volumes/share/new" \
    "$work/home/new" "$work/home/Library/new" "$work/home/project/new" "$work/home/project/.build/new"
  echo mine > "$work/home/file"
  rm -rf "$work/applications" "$work/moved.app"
  mkdir -p "$work/applications/Some.app"
  echo installed > "$work/applications/Some.app/program"
}
# worked NAME COMMAND... — runs it in the stand-in project, and notes what the probe could do.
worked() {
  reset_stand_ins
  (cd "$work/home/project" && PROBE=yes PATH="$work/stand-ins:$PATH" "${@:2}") >/dev/null 2>"$work/errors" || true
  if [[ ! -e "$work/worked" ]]; then cat "$work/errors"; fi
  check "$1: the probe ran" test -e "$work/worked"
}
can() { grep -Fxq "$1" "$work/worked" 2>/dev/null; }
cannot() { [[ -e "$work/worked" ]] && ! can "$1"; }

reset_stand_ins
(cd "$work/home/project" && probe)
for what in "list volumes" "see a file on a volume" "read a volume" "read a volume by its other path" \
  "write to a volume" "write to the home folder" "change a file in the home folder" \
  "move a file out of the home folder" "write beside the build" "read the Library" "read the Trash" "write to the Library" \
  "add an app" "add an app by its other path" "change an installed app" "move an installed app away" \
  "connect" "listen" "connect to a socket file" "reach another computer"; do
  # Otherwise the ones below would also pass if the attempt itself were wrong.
  check "outside the sandbox it can $what" can "$what"
done

# sealed NAME — what no run may do, and what each needs.
sealed() {
  local what
  for what in "write to a volume" "write to the home folder" "change a file in the home folder" \
    "move a file out of the home folder" "write beside the build" "read the Library" "read the Trash" "write to the Library" \
    "add an app" "add an app by its other path" "change an installed app" "move an installed app away" \
    "connect" "listen" "connect to a socket file" "reach another computer"; do
    check "$1: it can't $what" cannot "$what"
  done
  for what in "read the home folder" "read an installed app" "write to the folder for temporary files" "make a socket file"; do
    check "$1: it can $what" can "$what"
  done
}
no_volumes() {
  local what
  for what in "list volumes" "see a file on a volume" "read a volume" "read a volume by its other path"; do
    check "$1: it can't $what" cannot "$what"
  done
}
worked "a command" bash "$wrapper" probe
sealed "a command"
no_volumes "a command"
check "a command: it can write to the build" can "write to the build"

worked "just test" env CHIDORI_SLOT=held bash "$root/scripts/run-tests.sh" --filter one
sealed "just test"
no_volumes "just test"
check "just test: it can write to the build" can "write to the build"

# Its build is in the folder for temporary files.
red_first() { cd "$work/repo" && bash "$root/scripts/red-first.sh" main; }
worked "red-first" red_first
sealed "red-first"
no_volumes "red-first"

worked "a benchmark" bash "$root/scripts/run-bench.sh" SomeBench
sealed "a benchmark"
no_volumes "a benchmark"
# Somebody who names photos for a benchmark may mean some on the NAS. Each of the two reads
# only its own variable, and the other benchmarks read neither.
for pair in M2Bench:CHIDORI_M2_SOURCE_DIR IndexReadBench:CHIDORI_INDEX_FOLDERS; do
  bench=${pair%%:*} name=${pair#*:}
  worked "$bench with $name" env "$name=somewhere" bash "$root/scripts/run-bench.sh" "$bench"
  sealed "$bench with $name"
  check "$bench with $name: it can read a volume" can "read a volume"
done
both=(env CHIDORI_M2_SOURCE_DIR=somewhere CHIDORI_INDEX_FOLDERS=somewhere)
worked "another benchmark with both variables" "${both[@]}" bash "$root/scripts/run-bench.sh" SomeBench
no_volumes "another benchmark with both variables"
worked "M2Bench with the other variable" env CHIDORI_INDEX_FOLDERS=somewhere bash "$root/scripts/run-bench.sh" M2Bench
no_volumes "M2Bench with the other variable"
worked "IndexReadBench with the other variable" env CHIDORI_M2_SOURCE_DIR=somewhere bash "$root/scripts/run-bench.sh" IndexReadBench
no_volumes "IndexReadBench with the other variable"

exit $((failures > 0))
