#!/usr/bin/env bash
# Tests for the reconcile-releases.yml audit — the safety net for milestones
# that merged to main but whose PROD run was superseded while queued and
# silently cancelled. Extracted from the workflow YAML at test time.
set -uo pipefail
cd "$(dirname "$0")/../.." || exit 1
source .github/scripts/test-lib.sh

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

AUDIT=$(extract_step .github/workflows/reconcile-releases.yml audit 'Check recent merges for missing deploys')

# --- fixture repository ------------------------------------------------------
# Commits are backdated at creation time: the audit deliberately skips merges
# younger than 2h (their deploy may still be in flight, or waiting on the prod
# approval gate), so a fixture built "now" would be skipped entirely and every
# assertion below would pass vacuously.
FIXTURE="$WORK/repo"
git init -q -b main "$FIXTURE"
(
  cd "$FIXTURE" || exit 1
  git config user.email t@t && git config user.name t
  export GIT_AUTHOR_DATE="2026-01-01T00:00:00Z" GIT_COMMITTER_DATE="2026-01-01T00:00:00Z"
  echo 1 > f && git add f && git commit -qm c1
  for name in alpha beta; do
    git checkout -q -b "milestone/$name"
    echo "$name" > f && git commit -qam "work on $name"
    git checkout -q main
    git merge -q --no-ff "milestone/$name" -m "Merge pull request #1 from org/milestone/$name"
  done
)
ALPHA=$(git -C "$FIXTURE" rev-parse milestone/alpha)
BETA=$(git -C "$FIXTURE" rev-parse milestone/beta)

# --- gh stub: which releases exist -------------------------------------------
STUB_DIR="$WORK/stub"; mkdir -p "$STUB_DIR/bin"
export STUB_DIR
cat > "$STUB_DIR/bin/gh" <<'GH'
#!/usr/bin/env bash
# gh release view <tag> --repo ... → exit 0 when the tag is listed
if [ "$1" = "release" ] && [ "$2" = "view" ]; then
  grep -qxF "$3" "$STUB_DIR/releases" && exit 0
  exit 1
fi
echo "unexpected gh call: $*" >&2
exit 1
GH
chmod +x "$STUB_DIR/bin/gh"
export PATH="$STUB_DIR/bin:$PATH"

tags_reset() {
  (cd "$FIXTURE" && git tag -l | while read -r t; do git tag -d "$t" > /dev/null; done)
  : > "$STUB_DIR/releases"
}

run_audit() {
  RS_EXIT=0
  (cd "$FIXTURE" && export GITHUB_REPOSITORY=org/repo GH_TOKEN=x \
    GITHUB_STEP_SUMMARY="$WORK/summary" && bash -e "$AUDIT") > "$WORK/log" 2>&1 || RS_EXIT=$?
  RS_LOG="$WORK/log"
}

## Fully deployed milestones -------------------------------------------------
tags_reset
(
  cd "$FIXTURE" || exit 1
  git tag build/stg/ms-alpha.2 "$ALPHA" && git tag build/prod/ms-alpha.2 "$ALPHA"
  git tag build/stg/ms-beta.3 "$BETA" && git tag build/prod/ms-beta.3 "$BETA"
)
printf 'release/ms-alpha.2\nrelease/ms-beta.3\n' > "$STUB_DIR/releases"
run_audit
check "audit passes when every merged milestone shipped" "$RS_EXIT" "0"

## The failure this exists to catch ------------------------------------------
# beta merged and was validated in staging, but its prod run was superseded:
# no build/prod tag and no Release.
tags_reset
(
  cd "$FIXTURE" || exit 1
  git tag build/stg/ms-alpha.2 "$ALPHA" && git tag build/prod/ms-alpha.2 "$ALPHA"
  git tag build/stg/ms-beta.3 "$BETA"
)
printf 'release/ms-alpha.2\n' > "$STUB_DIR/releases"
run_audit
note "audit fails when a merged milestone never reached prod" \
  "$([ "$RS_EXIT" != 0 ] && echo yes || echo no)"
note "audit names the missing build" \
  "$(grep -q 'ms-beta.3' "$RS_LOG" && echo yes || echo no)"
note "audit explains the superseded-run cause" \
  "$(grep -q 'superseded' "$RS_LOG" && echo yes || echo no)"
note "audit writes recovery instructions to the run summary" \
  "$(grep -q 'gh workflow run on-main.yml' "$WORK/summary" && echo yes || echo no)"

## Half-completed runs warn but do not fail ----------------------------------
# A prod tag with no Release (or vice versa) means the deploy or the release
# job half-completed — worth surfacing, not worth failing the audit.
tags_reset
(
  cd "$FIXTURE" || exit 1
  git tag build/stg/ms-alpha.2 "$ALPHA" && git tag build/prod/ms-alpha.2 "$ALPHA"
  git tag build/stg/ms-beta.3 "$BETA" && git tag build/prod/ms-beta.3 "$BETA"
)
printf 'release/ms-alpha.2\n' > "$STUB_DIR/releases"
run_audit
check "audit tolerates a tagged deploy whose Release is missing" "$RS_EXIT" "0"
note "audit warns about the inconsistency" \
  "$(grep -q '::warning::' "$RS_LOG" && echo yes || echo no)"

## Non-milestone merges are ignored -------------------------------------------
tags_reset
(
  cd "$FIXTURE" || exit 1
  export GIT_AUTHOR_DATE="2026-01-01T00:00:00Z" GIT_COMMITTER_DATE="2026-01-01T00:00:00Z"
  git checkout -q -b chore/docs
  echo docs > f && git commit -qam "docs"
  git checkout -q main
  git merge -q --no-ff chore/docs -m "Merge pull request #9 from org/chore/docs"
  git tag build/stg/ms-alpha.2 "$ALPHA" && git tag build/prod/ms-alpha.2 "$ALPHA"
  git tag build/stg/ms-beta.3 "$BETA" && git tag build/prod/ms-beta.3 "$BETA"
)
printf 'release/ms-alpha.2\nrelease/ms-beta.3\n' > "$STUB_DIR/releases"
run_audit
check "audit ignores merges that are not milestones" "$RS_EXIT" "0"

finish
