#!/usr/bin/env bash
# Tests for the local merge gate, in a throwaway repository with fake `gh`,
# `just` and `xcodebuild` commands. Usage: scripts/tests/local-check.test.sh
set -euo pipefail

scripts="$(cd "$(dirname "$0")/.." && pwd)"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export WORK="$work"
failures=0

mkdir "$work/bin"
# PULL is what the pull request query prints: base branch, tab, labels.
cat > "$work/bin/gh" <<'GH'
#!/usr/bin/env bash
case "$*" in
  "repo view"*) echo owner/repo ;;
  *"/pulls"*) printf '%s' "$PULL" ;;
  *"/statuses/"*) printf '%s\n' "$*" >> "$WORK/statuses" ;;
esac
GH
cat > "$work/bin/just" <<'JUST'
#!/usr/bin/env bash
echo "just $* ffmpeg=${CHIDORI_REQUIRE_FFMPEG:-}" >> "$WORK/calls"
[[ ! -e broken && ! -e untracked ]]
JUST
printf '#!/usr/bin/env bash\necho "Build version 27X1"\n' > "$work/bin/xcodebuild"
chmod +x "$work/bin/"*
export PATH="$work/bin:$PATH"

git init --quiet --bare --initial-branch=main "$work/origin.git"
git init --quiet --initial-branch=main "$work/repo"
cd "$work/repo"
git config user.name test
git config user.email test@example.invalid
git config commit.gpgsign false
git remote add origin "$work/origin.git"
mkdir scripts
cp "$scripts/changed-paths.sh" scripts/
# main's red-first passes unless the commit holds not-red.
printf 'echo "red-first $1" >> "$WORK/calls"\n[[ ! -e not-red ]]\n' > scripts/red-first.sh
git add scripts
git commit --quiet -m base
git push --quiet origin main

# expect STATUS POSTED CALLS NAME PULL FILE... — commits the files on a branch,
# runs the gate, then checks its exit status, the posted status and the calls.
expect() {
  local want=$1 posted=$2 calls=$3 name=$4 got=0 file output statuses made
  PULL=$5
  export PULL
  shift 5
  git checkout --quiet -B topic main
  for file in "$@"; do
    mkdir -p "$(dirname "$file")"
    echo change > "$file"
    git add -- "$file"
  done
  git commit --quiet -m "$name"
  : > "$work/statuses"
  : > "$work/calls"
  touch untracked
  output=$(bash "$scripts/local-check.sh" 2>&1) || got=$?
  rm untracked
  statuses=$(cat "$work/statuses")
  made=$(paste -sd ';' "$work/calls")
  if [[ $got == "$want" && $made == "$calls" && $statuses == *"$posted"* &&
    (-n "$posted" || -z "$statuses") && $(git worktree list | wc -l) -eq 1 ]]; then
    echo "ok: $name"
  else
    printf 'FAILED: %s: exit %s, calls "%s", statuses "%s", output:\n%s\n' \
      "$name" "$got" "$made" "$statuses" "$output"
    failures=$((failures + 1))
  fi
}

check="just check ffmpeg=1"
expect 0 "state=success -f context=Local check -f description=just check passed with Xcode 27X1" "$check" \
  "passing code" $'main\t,ci,' Sources/A.swift
expect 1 "state=failure" "$check" "failing check" $'main\t,behavior,' broken
expect 0 "docs only, no build" "" "docs only" $'main\t,,' docs/a.md
expect 0 "red-first passed" "$check;red-first origin/main" "behavior label" $'main\t,m3,behavior,' Sources/A.swift
expect 1 "red-first failed" "$check;red-first origin/main" "behavior label, not red" $'main\t,behavior,' not-red
expect 1 "" "" "no open pull request" "" Sources/A.swift
expect 0 "just check passed" "$check" "a pull request that rewrites the classifier" $'main\t,,' scripts/changed-paths.sh

if ((failures > 0)); then
  echo "$failures local-check test(s) failed" >&2
  exit 1
fi
