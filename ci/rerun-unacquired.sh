#!/usr/bin/env bash
# Reruns the jobs that no runner picked up (see .github/workflows/rerun-unacquired.yml).
#
#   rerun-unacquired.sh RUN_ID    this run, right after it failed, if it was its first attempt
#   rerun-unacquired.sh           the latest run of each workflow below on each branch, if it failed
#                                 at least MIN_AGE_MIN minutes ago, was created in the last MAX_AGE_H
#                                 hours and has had fewer than MAX_ATTEMPTS attempts
#
# A run is rerun only when every failed job never got a runner: no runner and no steps, so none of
# our code ran. Needs gh (GH_TOKEN), jq and REPO (owner/name). DRY_RUN=1 only says what it would do.
set -euo pipefail

: "${REPO:?owner/name of the repository}"
MAX_ATTEMPTS=${MAX_ATTEMPTS:-8}
MIN_AGE_MIN=${MIN_AGE_MIN:-90}
MAX_AGE_H=${MAX_AGE_H:-24}
WORKFLOWS=(build-platforms.yml testnet-platforms.yml platform-sync.yml)

# rerun_if_unacquired RUN_ID ATTEMPT
rerun_if_unacquired() {
  local id=$1 attempt=$2 bad total unacquired downstream
  # jobs that did not succeed and were not skipped by design
  bad=$(gh api "repos/$REPO/actions/runs/$id/attempts/$attempt/jobs?per_page=100" |
    jq '[.jobs[] | select(.conclusion != "success" and .conclusion != "skipped")]') || return 1
  [ -n "$bad" ] || return 1 # said here: the caller's || turns set -e off
  total=$(jq 'length' <<<"$bad")
  unacquired=$(jq '[.[] | select(.conclusion == "cancelled" and (.steps | length) == 0 and (.runner_name // "") == "")] | length' <<<"$bad")
  # a job that only compares the results of the others fails when one of those never ran
  downstream=$(jq '[.[] | select(.name == "Compare the digests" and (.steps | length) > 0)] | length' <<<"$bad")
  jq -r '.[] | "  \(.name): \(.conclusion), steps \(.steps | length), runner \(.runner_name // "" | if . == "" then "none" else . end)"' <<<"$bad"
  if [ "$unacquired" -eq 0 ] || [ $((unacquired + downstream)) -ne "$total" ]; then
    echo "run $id: not only unacquired jobs failed ($unacquired unacquired, $downstream comparison, of $total): no rerun"
    return
  fi
  echo "run $id: no failed job got a runner: rerunning them (attempt $((attempt + 1)))"
  [ -n "${DRY_RUN:-}" ] || gh run rerun "$id" --failed --repo "$REPO"
}

if [ $# -gt 0 ]; then
  read -r attempt conclusion < <(gh api "repos/$REPO/actions/runs/$1" --jq '"\(.run_attempt) \(.conclusion)"')
  if [ "$conclusion" != failure ] || [ "$attempt" -ne 1 ]; then
    echo "run $1: $conclusion, attempt $attempt: left to the scheduled reruns"
    exit 0
  fi
  rerun_if_unacquired "$1" "$attempt"
  exit 0
fi

status=0
for workflow in "${WORKFLOWS[@]}"; do
  echo "$workflow"
  # the latest run of each branch, pull requests apart from pushes and schedules: an older one is superseded
  runs=$(gh api "repos/$REPO/actions/workflows/$workflow/runs?per_page=50" |
    jq -r --argjson attempts "$MAX_ATTEMPTS" --argjson age "$((MIN_AGE_MIN * 60))" --argjson old "$((MAX_AGE_H * 3600))" '
      .workflow_runs | group_by([.head_repository.full_name, .head_branch, .event]) | map(max_by(.created_at)) | .[]
      | select(.conclusion == "failure" and .run_attempt < $attempts)
      | select(now - (.updated_at | fromdate) >= $age and now - (.created_at | fromdate) <= $old)
      | "\(.id) \(.run_attempt)"')
  while read -r id attempt; do
    [ -n "$id" ] || continue
    # one run that cannot be rerun does not keep the others waiting, but the workflow shows it
    rerun_if_unacquired "$id" "$attempt" </dev/null || { echo "run $id: could not be rerun" >&2; status=1; }
  done <<<"$runs"
done
exit $status
