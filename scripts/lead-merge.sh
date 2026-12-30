#!/usr/bin/env bash
# The Lead's merge (ADR-0032, decision 1): squash-merge one green pull request into main without a
# Signed-off-by. The squash commit carries the pull request's Assisted-by trailers, so the dco
# check on main accepts it as awaiting the maintainer's certification (make certify).
#
#   lead-merge.sh <pr> [<repo>]
#
# The repository defaults to $ORG/$REPO (LinuxHello/linux-hello). A pull request is merged only if
# it is open, not a draft, not from a fork, GitHub reports it CLEAN (every required check green, up
# to date with its base), at least one of its commits has an Assisted-by trailer, and it changes
# none of the files that govern this process: those the maintainer merges himself (decision 5). One
# exception (amendment of 2026-12-28): a change of .github/workflows/ci.yml that only adds Ubuntu
# packages to an "apt-get install" that is there already (only-adds-packages.py).
set -euo pipefail

pr=${1:-}
[[ -n "${2:-}" ]] && REPO=$2
source "$(dirname "$0")/../common.sh"
slug="$ORG/$REPO"
[[ "$pr" =~ ^[0-9]+$ ]] || die "usage: $0 <pr> [<repo>]"
command -v gh >/dev/null || die "gh not installed"
gh auth status >/dev/null 2>&1 || die "gh not authenticated"

# The dco check, the release gate and the merge and certification tools, in each repository.
governing='^(scripts/ci/dco-check\.sh|scripts/dco-check\.sh|scripts/ci/test-dco-check\.sh|scripts/test-dco-check\.sh|\.github/workflows/(ci|dco|release)\.yml|scripts/(lead-merge|certify|merge|merge-rules)\.sh|scripts/only-adds-packages\.py|ruleset-main\.json)$'

info=$(gh pr view "$pr" --repo "$slug" --json state,isDraft,isCrossRepository,mergeStateStatus,title,body,commits,files,baseRefName,headRefOid)
why=$(jq -r '
  if .state != "OPEN" then "not open (\(.state))"
  elif .isDraft then "a draft"
  elif .isCrossRepository then "from a fork"
  elif .mergeStateStatus != "CLEAN" then "not CLEAN (\(.mergeStateStatus)): checks failing or pending, or behind its base"
  else "ok" end' <<<"$info")
[[ "$why" == ok ]] || die "PR #$pr is $why; not merged"

trailers=$(jq -r '.commits[].messageBody' <<<"$info" | grep -E '^Assisted-by: ' | sort -u || true)
[[ -n "$trailers" ]] || die "PR #$pr has no commit with an Assisted-by trailer: it is not the Lead's to merge (make merge)"

hits=$(jq -r '.files[].path' <<<"$info" | grep -E "$governing" || true)
head=$(jq -r .headRefOid <<<"$info")
ci=.github/workflows/ci.yml
if [[ "$hits" == "$ci" ]]; then
  tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
  at() { gh api -H "Accept: application/vnd.github.raw+json" "repos/$slug/contents/$ci?ref=$1"; }
  # The base by its branch name: gh 2.46, which Ubuntu 26.04 ships, has no baseRefOid. The merge base
  # would do as well: a CLEAN pull request is up to date with its base.
  if at "$(jq -r .baseRefName <<<"$info")" >"$tmp/before" && at "$head" >"$tmp/after" \
     && added=$(python3 -I "$(dirname "$0")/only-adds-packages.py" 3<"$tmp/before" 4<"$tmp/after"); then
    log "$ci only gets more Ubuntu packages: $added"
    hits=
  fi
fi
[[ -z "$hits" ]] || die "PR #$pr changes files that govern merging and certification; the maintainer merges it (ADR-0032, decision 5):"$'\n'"$hits"

title=$(jq -r .title <<<"$info")
body=$(printf '%s\n\n%s\n' "$(jq -r .body <<<"$info")" "$trailers")
gh pr merge "$pr" --repo "$slug" --squash --match-head-commit "$head" --subject "$title (#$pr)" --body "$body"
log "merged #$pr: $title (awaits certification)"
