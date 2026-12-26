# shellcheck shell=bash
# What has to pass before a merge, and how each result is judged.
# local-check.sh and merge.sh source this file, so that both do the same.
#
# They set `tmp` (a temporary folder) and define `run_in FOLDER COMMAND...`, which
# runs a command there and returns its status. A part that doesn't pass sets
# `result`, and returns 1 only if that is the commit's fault: any other status says
# nothing about the commit.
# shellcheck disable=SC2034,SC2154  # Those variables cross the files.

# Like the Justfile, it comes from this checkout.
slot="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/slot.sh"

# copy_from MAIN SCRIPT... — takes the scripts that decide from main, so that a
# pull request can't loosen the rules that judge it.
copy_from() {
  local script
  for script in "${@:2}"; do
    git show "$1:scripts/$script" > "$tmp/$script" || return
  done
}

# judge STATUS PART — returns 0 if the part passed. One that got no build slot or
# was stopped, by its time limit or by hand, says nothing about the commit: `just`
# ends with 130 after Ctrl-C, and slot.sh with 143. The statuses of other signals
# mean that something crashed, which running it again wouldn't change.
judge() {
  case $1 in
    0) return 0 ;;
    75) result="$2 got no build slot; run it again" ;;
    124) result="$2 took too long; run it again" ;;
    130 | 143) result="$2 was interrupted; run it again" ;;
    *) result="$2 failed"; return 1 ;;
  esac
  return "$1"
}
# works TOOL ARGUMENT... — tries a tool before the commit is judged with it.
works() {
  if ! "$@" >/dev/null 2>&1; then
    result="$1 doesn't work on this Mac"
    return 69
  fi
}

# True when the commit $2 changes only docs, compared with $1.
docs_only() {
  [[ "$(bash "$tmp/changed-paths.sh" "$1" "$2")" == true ]]
}

# True when the commit $2 changes the scripts, the Justfile or what else their
# tests and ShellCheck read, compared with $1, and also when git can't tell.
scripts_changed() {
  ! git diff --quiet "$1...$2" -- :/scripts :/Justfile :/.shellcheckrc \
    :/Sources/ChidoriApp/App/AppBuild.swift :/Assets/AppIcon/Chidori.icns
}

# check_commit FOLDER COMMIT MAIN — checks the commit, which is checked out in the
# folder. `result` says what was done.
check_commit() {
  local status=0 recipe summary
  if docs_only "$3" "$2"; then
    summary="docs only, no build"
  else
    works xcodebuild -version || return
    # A missing ffmpeg must fail the video tests, never skip them.
    run_in "$1" env CHIDORI_REQUIRE_FFMPEG=1 just check || status=$?
    judge "$status" "just check" || return
    summary="just check passed with Xcode $(xcodebuild -version | awk '/^Build version/ { print $3 }')"
  fi
  if scripts_changed "$3" "$2"; then
    works shellcheck --version || return
    for recipe in test-scripts lint-scripts; do
      run_in "$1" just "$recipe" || status=$?
      judge "$status" "just $recipe" || return
    done
    summary="$summary; scripts tested and linted"
  fi
  result=$summary
}

# red_first FOLDER MAIN — checks the first commit of the branch that is checked
# out in the folder.
red_first() {
  local status=0
  works xcodebuild -version || return
  run_in "$1" bash "$slot" 900 bash "$tmp/red-first.sh" "$2" || status=$?
  judge "$status" red-first
}
