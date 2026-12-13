#!/usr/bin/env bash
# Where does CI time go? For each workflow file: the last N successful runs on main,
# per-run and per-job durations, the average, and the slowest steps.
#
# Usage:
#   bash scripts/workflow-timings.sh ci.yml docker-publish.yml | tee timings-before-node.txt
#   REPO=owner/other-repo bash scripts/workflow-timings.sh ci.yml
# Env: REPO (default: current repo), BRANCH (default: main), LIMIT (default: 10), TOP (default: 8)
set -euo pipefail

command -v gh >/dev/null || { echo "gh CLI not found: winget install --id GitHub.cli -e" >&2; exit 1; }
[ $# -gt 0 ] || { echo "usage: $0 <workflow.yml> [more.yml ...]" >&2; exit 2; }

REPO=${REPO:-$(gh repo view --json nameWithOwner --jq .nameWithOwner)}
BRANCH=${BRANCH:-main}
LIMIT=${LIMIT:-10}
TOP=${TOP:-8}

DUR='def secs(a; b): if (a // "") == "" or (b // "") == "" then 0 else ((b|fromdateiso8601) - (a|fromdateiso8601)) end;'

for wf in "$@"; do
  echo "================================================================"
  echo "$REPO  ·  $wf  ·  last $LIMIT successful runs on $BRANCH  ·  $(date -u +%FT%TZ)"
  echo "================================================================"

  ids=$(gh api "repos/$REPO/actions/workflows/$wf/runs?branch=$BRANCH&status=success&per_page=$LIMIT" \
          --jq '.workflow_runs[].id')
  if [ -z "$ids" ]; then echo "(no successful runs found)"; echo; continue; fi

  steps_file=$(mktemp)
  total=0; n=0
  for id in $ids; do
    run_secs=$(gh api "repos/$REPO/actions/runs/$id" \
                 --jq "$DUR secs(.run_started_at; .updated_at)")
    sha=$(gh api "repos/$REPO/actions/runs/$id" --jq '.head_sha[0:7]')
    printf '\nrun %s (%s): %dm%02ds\n' "$id" "$sha" $((run_secs/60)) $((run_secs%60))
    total=$((total + run_secs)); n=$((n + 1))

    # per job
    gh api --paginate "repos/$REPO/actions/runs/$id/jobs?per_page=100" \
      --jq "$DUR .jobs[] | \"  \(secs(.started_at; .completed_at))s\t\(.name)\"" \
      | sort -t$'\t' -k2

    # per step, collected for the "slowest steps" table: secs<TAB>job › step
    gh api --paginate "repos/$REPO/actions/runs/$id/jobs?per_page=100" \
      --jq "$DUR .jobs[] | .name as \$j | .steps[]? | \"\(secs(.started_at; .completed_at))\t\(\$j) › \(.name)\"" \
      >> "$steps_file"
  done

  avg=$((total / n))
  printf '\naverage over %d runs: %dm%02ds\n' "$n" $((avg/60)) $((avg%60))

  echo
  echo "top $TOP slowest steps (average seconds across runs):"
  awk -F'\t' '{ s[$2]+=$1; c[$2]++ } END { for (k in s) printf "%6.1fs\t%s\n", s[k]/c[k], k }' "$steps_file" \
    | sort -rn | head -n "$TOP"
  rm -f "$steps_file"
  echo
done
