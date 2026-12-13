#!/usr/bin/env bash
# Pin every `uses: owner/repo[/path]@<tag>` in .github/workflows to the full commit SHA:
#   uses: owner/repo@<40-hex-sha> # <tag>
# SHAs come from `git ls-remote` (public repos, no token needed). Annotated tags are
# dereferenced (^{}) so the SHA is the commit, not the tag object.
# Skips: local actions (./...), docker:// images, refs that are already a SHA.
# Dependabot (github-actions ecosystem) keeps updating the SHA together with the comment.
#
# Usage (repo root):  bash scripts/pin-actions.sh --dry-run   # show what would change
#                     bash scripts/pin-actions.sh             # rewrite files in place
set -euo pipefail

DRY=0; [ "${1:-}" = "--dry-run" ] && DRY=1
DIR=${WORKFLOWS_DIR:-.github/workflows}
declare -A CACHE=()
pinned=0; files=0; failed=0

resolve() {   # owner/repo ref -> commit sha (empty on failure)
  local repo=$1 ref=$2 key="$1@$2" out sha
  if [ -n "${CACHE[$key]+x}" ]; then echo "${CACHE[$key]}"; return; fi
  out=$(git ls-remote "https://github.com/$repo.git" "refs/tags/$ref" "refs/tags/$ref^{}" "refs/heads/$ref" 2>/dev/null || true)
  # prefer the dereferenced commit of an annotated tag, then the tag, then a branch
  sha=$(awk -v r="refs/tags/$ref^{}" '$2==r {print $1; exit}' <<<"$out")
  [ -n "$sha" ] || sha=$(awk -v r="refs/tags/$ref" '$2==r {print $1; exit}' <<<"$out")
  [ -n "$sha" ] || sha=$(awk -v r="refs/heads/$ref" '$2==r {print $1; exit}' <<<"$out")
  CACHE[$key]=$sha
  echo "$sha"
}

shopt -s nullglob
for f in "$DIR"/*.yml "$DIR"/*.yaml; do
  changed=0
  tmp=$(mktemp)
  while IFS= read -r line || [ -n "$line" ]; do
    line=${line%$'\r'} 
    # capture: indent+"uses:" | owner/repo[/path] | ref | rest
    if [[ "$line" =~ ^([[:space:]-]*uses:[[:space:]]*)([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)(/[^@[:space:]]*)?@([^[:space:]#]+)(.*)$ ]]; then
      prefix=${BASH_REMATCH[1]}; repo=${BASH_REMATCH[2]}; sub=${BASH_REMATCH[3]}
      ref=${BASH_REMATCH[4]};    rest=${BASH_REMATCH[5]}
      if [[ "$ref" =~ ^[0-9a-f]{40}$ ]]; then printf '%s\n' "$line" >> "$tmp"; continue; fi
      sha=$(resolve "$repo" "$ref")
      if [ -z "$sha" ]; then
        echo "WARN  $f: cannot resolve $repo@$ref, left as is" >&2
        failed=$((failed + 1)); printf '%s\n' "$line" >> "$tmp"; continue
      fi
      new="${prefix}${repo}${sub}@${sha} # ${ref}"
      echo "$f: $repo$sub@$ref -> $sha"
      printf '%s\n' "$new" >> "$tmp"
      changed=1; pinned=$((pinned + 1))
    else
      printf '%s\n' "$line" >> "$tmp"
    fi
  done < "$f"
  if [ "$changed" = 1 ]; then
    files=$((files + 1))
    if [ "$DRY" = 0 ]; then cat "$tmp" > "$f"; fi
  fi
  rm -f "$tmp"
done

echo "pinned $pinned reference(s) in $files file(s)$([ "$DRY" = 1 ] && echo ' (dry run, nothing written)'); unresolved: $failed"
[ "$failed" = 0 ]
