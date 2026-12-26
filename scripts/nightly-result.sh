#!/usr/bin/env bash
# Say how the last CI run on main ended, and how long ago. A failure is a warning.
#
# Usage: scripts/nightly-result.sh OWNER/REPO [RUN_ID]
#
# With the number of a run that just ended, it also keeps one issue open while
# main fails: it opens the issue, adds each further failure, and closes it after a
# run that passes. .github/workflows/nightly-result.yml does that. `just merge`
# only asks, and so also notices when that workflow didn't do its work (docs/CI.md).
set -euo pipefail

if (($# < 1 || $# > 2)) || [[ ! $1 =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ || ! ${2:-0} =~ ^[0-9]+$ ]]; then
  echo "usage: $0 OWNER/REPO [RUN_ID]" >&2
  exit 2
fi
repo=$1
reported=${2:-}
title="The nightly CI run on main failed"
actions="https://github.com/$repo/actions/workflows"

# `just merge` waits for this, so it must not hang.
gh() { timeout --foreground -s KILL 20 gh "$@"; }

# The run that ended last counts, not the one with the highest number: GitHub can
# cancel a waiting run while an older one still goes on. A run that is being repeated
# counts with its attempt before. One line per run: when it ended, its number, how it
# ended, whether it is being repeated, its page and its commit.
ended='[(.updated_at | fromdate), .id, .conclusion, $again, .html_url, .head_sha[0:7]] | @tsv'
run_line="if .status == \"completed\" then \"no\" as \$again | $ended
  elif .run_attempt > 1 then \"again \(.id) \(.run_attempt - 1)\" else empty end"
runs=$(gh api "repos/$repo/actions/workflows/ci.yml/runs?branch=main&per_page=30" --jq ".workflow_runs[] | $run_line")
# GitHub's list can be behind for the run that is reported. If it still has the attempt
# before, that one is there twice, and the line with "yes" is sorted last and counts.
if [[ -n $reported ]]; then
  runs="$runs
$(gh api "repos/$repo/actions/runs/$reported" --jq "$run_line")"
fi
last=$(while read -r line; do
  if [[ $line == again* ]]; then
    read -r _ id attempt <<< "$line"
    gh api "repos/$repo/actions/runs/$id/attempts/$attempt" --jq "\"yes\" as \$again | $ended" || exit
  elif [[ -n $line ]]; then
    echo "$line"
  fi
done <<< "$runs" | sort -n | tail -n 1)
if [[ -z $last ]]; then
  echo "WARNING: no CI run on main has ended; look at $actions/ci.yml"
  exit
fi
IFS=$'\t' read -r end id conclusion again url commit <<< "$last"
age=$(($(date +%s) - end))
if [[ -n $reported && $again == yes ]]; then
  echo "Run $id is running again; its next end counts."
  exit
fi
# Only the workflow opens issues as this user, so nobody else's can be meant.
issues=$(gh api "repos/$repo/issues?state=open&creator=github-actions%5Bbot%5D&per_page=100" --jq ".[] | select(.title == \"$title\") | .number")

if [[ -n $reported ]]; then
  text="[Run $id]($url) of \`$commit\` ended with \`$conclusion\`."
  if [[ $conclusion == success ]]; then
    for issue in $issues; do gh issue close "$issue" --repo "$repo" --comment "$text"; done
  elif [[ -n $issues ]]; then
    gh issue comment "${issues%%$'\n'*}" --repo "$repo" --body "$text"
  else
    gh issue create --repo "$repo" --title "$title" --body "$text

Each further failure is added here, and the next run that passes closes this issue (\`docs/CI.md\`, Additional checks)."
  fi
fi

if ((age < 7200)); then ago="$((age / 60)) minutes ago"
elif ((age < 172800)); then ago="$((age / 3600)) hours ago"
else ago="$((age / 86400)) days ago"; fi
if [[ $again == yes ]]; then ago="$ago and is running again"; fi
issue=${issues%%$'\n'*}
verdict="passed $ago"
advice=""
# What the workflow should have done by now; it needs a few minutes, and leaves a
# run that is being repeated to its next end.
unreported=""
if [[ $conclusion == success ]]; then
  if [[ -n $issue ]]; then unreported="Issue #$issue is still open"; fi
else
  verdict="ended with $conclusion $ago: $url"
  advice=". Fixing main comes first${issue:+; see issue #$issue}"
  if [[ -z $issue ]]; then unreported="There is no open issue about it"; fi
fi
if [[ -n $unreported && $again == no ]] && ((age >= 900)); then advice="$advice. $unreported: look at $actions/nightly-result.yml"; fi
# A run starts every day, but GitHub can be hours late.
if ((age >= 172800)); then advice="$advice. No newer run has ended: look at $actions/ci.yml"; fi
if [[ $conclusion == success && -z $advice ]]; then
  echo "The last CI run on main $verdict"
else
  echo "WARNING: the last CI run on main $verdict$advice"
fi
