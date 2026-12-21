#!/usr/bin/env bash
# Rerun failed jobs of a workflow run in which GitHub canceled a job it never
# gave a runner. Such a job waits in the queue and ends `cancelled` with no
# runner, no steps and GitHub's "not acquired by Runner" annotation.
#
# Usage: scripts/rerun-never-started.sh <owner/repo> <run-id> <attempt>
#
# The script reruns only when:
# - the attempt is still the run's latest;
# - the run ended `failure` (a canceled run is never rerun);
# - the run is the newest of its branch and event;
# - a never-started job has the not-acquired annotation;
# - no other job failed for real;
# - the attempt is below the automatic-rerun cap.
#
# It never checks out or executes the CI run's code. All inputs are passed to
# the GitHub API as arguments, never interpolated into shell code.
set -euo pipefail

if (($# != 3)); then
  echo "usage: $0 <owner/repo> <run-id> <attempt>" >&2
  exit 2
fi

repo="$1"
run_id="$2"
attempt="$3"
if [[ ! "$repo" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] ||
   [[ ! "$run_id" =~ ^[0-9]+$ ]] ||
   [[ ! "$attempt" =~ ^[0-9]+$ ]]; then
  echo "invalid arguments: repo='$repo' run-id='$run_id' attempt='$attempt'" >&2
  exit 2
fi

max_attempts=4
not_acquired="The job was not acquired by Runner"
api="repos/$repo"

run_json=$(gh api "$api/actions/runs/$run_id")
run_attempt=$(jq -r '.run_attempt' <<<"$run_json")
run_conclusion=$(jq -r '.conclusion // ""' <<<"$run_json")
workflow_id=$(jq -r '.workflow_id' <<<"$run_json")
head_branch=$(jq -r '.head_branch // ""' <<<"$run_json")
event=$(jq -r '.event // ""' <<<"$run_json")

if [[ "$run_attempt" != "$attempt" ]]; then
  echo "Not rerun: the run is at attempt $run_attempt already, so attempt $attempt was rerun."
  exit 0
fi
if [[ "$run_conclusion" != "failure" ]]; then
  echo "Not rerun: the run ended $run_conclusion; a canceled run is never rerun."
  exit 0
fi

newest_run() {
  gh api --method GET "$api/actions/workflows/$workflow_id/runs" \
    -f "branch=$head_branch" -f "event=$event" -F per_page=1 \
    --jq '.workflow_runs[0].id // empty'
}

newest_id=$(newest_run)
if [[ "$newest_id" != "$run_id" ]]; then
  echo "Not rerun: run $newest_id is newer on $head_branch ($event), so this one is superseded."
  exit 0
fi

jobs_json=$(
  gh api --paginate "$api/actions/runs/$run_id/attempts/$attempt/jobs?per_page=100" \
    --jq '.jobs[] | tojson' | jq -s '.'
)

candidates=$(jq -r '
  .[] | select(
    .conclusion == "cancelled"
    and ((.runner_name // "") == "")
    and (((.steps // []) | length) == 0)
  ) | .id
' <<<"$jobs_json")

annotations='[]'
if [[ -n "$candidates" ]]; then
  annotations=$(
    while IFS= read -r job_id; do
      [[ -n "$job_id" ]] || continue
      gh api --paginate "$api/check-runs/$job_id/annotations" \
        --jq '.[] | .message | tojson' |
        jq -s --argjson id "$job_id" '{id: $id, messages: .}'
    done <<<"$candidates" | jq -s '.'
  )
fi

decision=$(
  jq -n \
    --argjson jobs "$jobs_json" \
    --argjson annotations "$annotations" \
    --argjson attempt "$attempt" \
    --arg not_acquired "$not_acquired" \
    --argjson max_attempts "$max_attempts" '
    def safe: (. // "") | tostring | gsub("[\r\n]"; " ") | gsub("::"; ": ");
    def never_started:
      .conclusion == "cancelled"
      and ((.runner_name // "") == "")
      and (((.steps // []) | length) == 0);
    def dropped:
      . as $job
      | never_started
      and any($annotations[]; .id == $job.id and any(.messages[]; startswith($not_acquired)));
    ($jobs | map(select(dropped))) as $dropped
    | ($jobs | map(select(
        (.conclusion != "success" and .conclusion != "skipped")
        and (dropped | not)
      ))) as $failed
    | if ($dropped | length) == 0 then
        {rerun: false, reason: "no job was dropped by GitHub before it started"}
      elif ($failed | length) > 0 then
        {rerun: false, reason: ("other jobs failed for real, so the run is left to a person: "
          + ($failed | map("\(.name | safe) (\(.conclusion | safe))") | join(", ")))}
      elif $attempt >= $max_attempts then
        {rerun: false, reason: ("attempt \($attempt) is the last one rerun automatically; GitHub dropped "
          + ($dropped | map(.name | safe) | join(", ")) + " again")}
      else
        {rerun: true, jobs: ($dropped | map(.name | safe)),
         reason: ("GitHub dropped " + ($dropped | map(.name | safe) | join(", ")) + " before any runner took it")}
      end
  '
)

if [[ "$(jq -r '.rerun' <<<"$decision")" != "true" ]]; then
  echo "Not rerun: $(jq -r '.reason' <<<"$decision")."
  exit 0
fi

newest_now=$(newest_run)
if [[ "$newest_now" != "$run_id" ]]; then
  echo "Not rerun: run $newest_now is newer on $head_branch ($event), so this one is superseded."
  exit 0
fi

gh api --method POST "$api/actions/runs/$run_id/rerun-failed-jobs" >/dev/null
echo "::notice::Reran the failed jobs of run $run_id (attempt $attempt): $(jq -r '.reason' <<<"$decision")."
