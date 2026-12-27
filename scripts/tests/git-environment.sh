# shellcheck shell=bash
# Each script test sources this file before its first git command.
#
# For what a hook or `git rebase --exec` calls, git sets GIT_DIR and more, and these
# win over the folder that git is started in. The tests then worked in the real
# repository instead of their own (#748). On its own line, so that a git that fails
# ends the test.
git_variables=$(git rev-parse --local-env-vars)
unset $git_variables

# repository_state FOLDER — its settings, refs, worktrees, index and files.
repository_state() {
  {
    git -C "$1" config --local --list
    git -C "$1" symbolic-ref -q HEAD
    git -C "$1" rev-parse HEAD
    git -C "$1" for-each-ref
    git -C "$1" worktree list --porcelain
    git -C "$1" ls-files --stage
    git -C "$1" status --porcelain
  } 2>&1 || true
}

# unchanged FOLDER STATE — whether the repository is still as it was. Otherwise it
# shows the difference.
unchanged() { diff <(echo "$2") <(repository_state "$1"); }

# The next two have git call a command in a linked worktree of a throwaway
# repository. They return 0 if the command passes and changes nothing there. The
# output is in $WORK/output.

# from_hook FOLDER COMMAND... — from a hook, during a commit that the hook refuses.
# It holds a new file, which an overwritten index would lose.
from_hook() {
  local folder=$1 before
  shift
  rm -rf "$WORK/hooks" "$WORK/passed"
  mkdir "$WORK/hooks"
  printf '#!/usr/bin/env bash\n%s && touch "$WORK/passed"\nexit 1\n' "$(printf '%q ' "$@")" > "$WORK/hooks/pre-commit"
  chmod +x "$WORK/hooks/pre-commit"
  echo staged > "$folder/staged"
  git -C "$folder" add staged
  before=$(repository_state "$folder")
  git -C "$folder" -c core.hooksPath="$WORK/hooks" commit --quiet -m refused > "$WORK/output" 2>&1 || true
  unchanged "$folder" "$before" >> "$WORK/output" && [[ -e "$WORK/passed" ]] &&
    git -C "$folder" rm --quiet --force staged
}
# from_rebase FOLDER COMMAND... — from `git rebase --exec`, after the last commit.
from_rebase() {
  local folder=$1 before status=0
  shift
  before=$(repository_state "$folder")
  git -C "$folder" rebase --quiet --exec "$(printf '%q ' "$@")" HEAD~1 > "$WORK/output" 2>&1 || status=$?
  unchanged "$folder" "$before" >> "$WORK/output" && ((status == 0))
}
