#!/usr/bin/env bash
# shellcheck disable=SC2015  # ok() always succeeds, so "test && ok || nok" never runs both
# Tests for lead-merge.sh with a fake gh that serves one pull request and records the merge. Never
# calls GitHub.
#   bash scripts/test-lead-merge.sh
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin"
pass=0; fail=0
ok()  { pass=$((pass + 1)); echo "ok   $1"; }
nok() { fail=$((fail + 1)); echo "FAIL $1"; local d="${2:-}"; echo "     ${d//$'\n'/$'\n'     }"; }
unset ORG REPO OWNER CLONE_DIR

cat >"$work/bin/gh" <<EOF
#!/usr/bin/env bash
case "\$*" in
  "auth status") ;;
  "pr view "*)
    # Like the real gh, refuse a field it does not know. The list is what lead-merge.sh may ask for,
    # each checked against gh 2.46 (Ubuntu 26.04); baseRefOid, for one, came later.
    fields=\$(sed -n 's/.*--json \([^ ]*\).*/\1/p' <<<"\$*")
    for f in \${fields//,/ }; do
      case "\$f" in
        state|isDraft|isCrossRepository|mergeStateStatus|title|body|commits|files|baseRefName|headRefOid) ;;
        *) echo "Unknown JSON field: \"\$f\"" >&2; exit 1 ;;
      esac
    done
    cat "$work/pr.json" ;;
  *"contents/.github/workflows/ci.yml?ref=before") cat "$work/before" ;;
  *"contents/.github/workflows/ci.yml?ref=after") cat "$work/after" ;;
  "pr merge "*) printf '%s\n' "\$@" >"$work/merge" ;;
  *) echo "unexpected gh \$*" >&2; exit 1 ;;
esac
EOF
chmod +x "$work/bin/gh"

pr_fx() { # <mergeStateStatus> <isDraft> <isCrossRepository> <commit body> <file>
  jq -n --arg m "$1" --argjson d "$2" --argjson x "$3" --arg b "$4" --arg f "$5" \
    '{state: "OPEN", isDraft: $d, isCrossRepository: $x, mergeStateStatus: $m, title: "Do a thing",
      body: "What and why.", commits: [{messageBody: $b}, {messageBody: $b}], files: [{path: $f}], baseRefName: "before", headRefOid: "after"}' >"$work/pr.json"
}
run() { rm -f "$work/merge"; status=0; out="$(PATH="$work/bin:$PATH" bash "$here/lead-merge.sh" "$@" 2>&1)" || status=$?; }
lead=$'Explain.\n\nAssisted-by: Claude Code (model)\nCo-Authored-By: Claude <noreply@example.com>'

# 1. A green pull request of the Lead: squash-merged, the trailer once, no Signed-off-by.
pr_fx CLEAN false false "$lead" crates/x/src/lib.rs
run 12
if [[ $status == 0 ]] && grep -qx -- '--squash' "$work/merge" && grep -qx 'Do a thing (#12)' "$work/merge" \
   && [[ "$(grep -c '^Assisted-by: Claude Code (model)$' "$work/merge")" == 1 ]] && ! grep -q 'Signed-off-by' "$work/merge" \
   && grep -q -- '--repo' "$work/merge" && grep -qx 'LinuxHello/linux-hello' "$work/merge"
then ok "merges a green Lead pull request with its Assisted-by trailer and no Signed-off-by"; else nok "green merge" "status $status: $out"$'\n'"$(cat "$work/merge" 2>/dev/null)"; fi

# 2. Not CLEAN, a draft, from a fork: refused, nothing merged.
for c in "BLOCKED false false" "CLEAN true false" "CLEAN false true"; do
  read -r m d x <<<"$c"; pr_fx "$m" "$d" "$x" "$lead" crates/x/src/lib.rs; run 12
  if [[ $status != 0 ]] && [[ ! -e "$work/merge" ]]; then ok "refuses a pull request that is $m/draft=$d/fork=$x"; else nok "refusal $c" "status $status: $out"; fi
done

# 3. No Assisted-by trailer: not the Lead's to merge.
pr_fx CLEAN false false $'A person wrote this.\n\nSigned-off-by: P <p@example.org>' crates/x/src/lib.rs
run 12
if [[ $status != 0 ]] && [[ ! -e "$work/merge" ]] && grep -q 'not the Lead' <<<"$out"; then ok "refuses a pull request without an Assisted-by trailer"; else nok "no trailer" "status $status: $out"; fi

# 4. Files that govern merging and certification: the maintainer merges those.
cat >"$work/before" <<'YML'
jobs:
  test:
    steps:
      - run: |
          apt-get update -qq
          DEBIAN_FRONTEND=noninteractive apt-get install --yes --no-install-recommends \
            cargo g++ \
            qt6-base-dev
      - run: cargo test --workspace
YML
sed 's/cargo test --workspace/true/' "$work/before" >"$work/after"
for f in scripts/ci/dco-check.sh scripts/dco-check.sh .github/workflows/release.yml .github/workflows/ci.yml .github/workflows/dco.yml scripts/certify.sh scripts/lead-merge.sh scripts/only-adds-packages.py ruleset-main.json; do
  pr_fx CLEAN false false "$lead" "$f"; run 12
  if [[ $status != 0 ]] && [[ ! -e "$work/merge" ]] && grep -q 'maintainer merges it' <<<"$out"; then ok "refuses a pull request that changes $f"; else nok "governing $f" "status $status: $out"; fi
done

# 4b. The one exception: ci.yml that only gets more Ubuntu packages.
ci_change() { # <description> <yes|no> <sed script>
  sed "$3" "$work/before" >"$work/after"; pr_fx CLEAN false false "$lead" .github/workflows/ci.yml; run 12
  if [[ $2 == yes ]]; then [[ $status == 0 && -e "$work/merge" ]] && ok "$1" || nok "$1" "status $status: $out"
  else [[ $status != 0 && ! -e "$work/merge" ]] && ok "$1" || nok "$1" "status $status: $out"; fi
}
ci_change "merges ci.yml with one more package" yes 's/qt6-base-dev/qt6-base-dev qt6-svg-plugins/'
ci_change "merges ci.yml with a package on a line of its own" yes 's/^            cargo g++/            jq \\\n&/'
ci_change "refuses ci.yml without a change it can read" no 's/zzz//'
ci_change "refuses ci.yml that drops a package" no 's/cargo g++/cargo jq/'
ci_change "refuses ci.yml that takes a package away with a minus" no 's/qt6-base-dev/qt6-base-dev cargo-/'
ci_change "refuses ci.yml with a package from a file or an address" no 's|qt6-base-dev|qt6-base-dev ./x.deb|'
ci_change "refuses ci.yml with another option of apt-get" no 's/--yes/--yes --allow-unauthenticated/'
ci_change "refuses ci.yml with a command after the packages" no 's/qt6-base-dev/qt6-base-dev; exit 0/'
ci_change "refuses ci.yml with a package and another change" no 's/qt6-base-dev/qt6-base-dev jq/; s/--workspace/--lib/'
ci_change "refuses ci.yml with a command after a backslash and an empty line" no 's/qt6-base-dev/qt6-base-dev \\\n\n            curl example.com/'
ci_change "refuses ci.yml with a command after a line with only a backslash" no 's/qt6-base-dev/&\n            \\\n            curl example.com/'
ci_change "refuses ci.yml with a new install command" no 's/^      - run: cargo test/      - run: apt-get install jq\n&/'
sed 's/qt6-base-dev/qt6-base-dev jq/' "$work/before" >"$work/after"
pr_fx CLEAN false false "$lead" .github/workflows/dco.yml; run 12
if [[ $status != 0 && ! -e "$work/merge" ]]; then ok "the exception is for ci.yml alone"; else nok "dco.yml" "status $status: $out"; fi

# 5. Another repository by name; bad usage.
pr_fx CLEAN false false "$lead" docs/x.md
run 3 linux-hello-architecture
if [[ $status == 0 ]] && grep -qx 'LinuxHello/linux-hello-architecture' "$work/merge"; then ok "merges in another repository named by its short name"; else nok "other repo" "status $status: $out"; fi
run abc
if [[ $status != 0 ]] && grep -q 'usage:' <<<"$out"; then ok "a non-numeric PR is a usage error"; else nok "usage" "status $status: $out"; fi

echo "$pass passed, $fail failed"
[[ $fail -eq 0 ]]
