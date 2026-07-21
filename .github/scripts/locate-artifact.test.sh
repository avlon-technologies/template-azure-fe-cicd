#!/usr/bin/env bash
# Tests for the STG promotion path in promote-staging.yml — the workflow that
# must deploy an existing package and can never build one. Extracted from the
# workflow YAML at test time (see test-lib.sh) against a stubbed gh.
set -uo pipefail
cd "$(dirname "$0")/../.." || exit 1
source .github/scripts/test-lib.sh

REPO_ROOT=$PWD
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

RESOLVE=$(extract_step .github/workflows/promote-staging.yml locate 'Resolve the commit to promote')
LOCATE=$(extract_step .github/workflows/promote-staging.yml locate 'Locate the verified package')

SHA_A=$(printf 'a%.0s' {1..40})
SHA_B=$(printf 'b%.0s' {1..40})
DIGEST=$(printf 'c%.0s' {1..64})

# The scripts source .github/scripts/*; give them a working directory that has
# them without exposing the rest of the repo.
SANDBOX="$WORK/sandbox"
mkdir -p "$SANDBOX/.github"
cp -r "$REPO_ROOT/.github/scripts" "$SANDBOX/.github/scripts"

# --- gh stub -----------------------------------------------------------------
#   $STUB_DIR/branch      branch HEAD sha ('' → branch not found)
#   $STUB_DIR/commit      resolved commit sha ('' → commit not found)
#   $STUB_DIR/compare     "<status> <ahead_by>" for compare <branch>...<sha>
#   $STUB_DIR/artifacts   candidate run ids
#   $STUB_DIR/run-<id>    "<workflow-path> <event> <head-sha> <head-branch>"
#   $STUB_DIR/markers     artifact names of the producing run
STUB_DIR="$WORK/stub"
mkdir -p "$STUB_DIR/bin"
export STUB_DIR
cat > "$STUB_DIR/bin/gh" <<'GH'
#!/usr/bin/env bash
url="$2"
jq_expr="${4:-}"
case "$url" in
  */branches/*)
    [ -s "$STUB_DIR/branch" ] || exit 1
    cat "$STUB_DIR/branch" ;;
  */compare/*)
    read -r status ahead < "$STUB_DIR/compare"
    case "$jq_expr" in
      *ahead_by*) echo "$ahead" ;;
      *) echo "$status" ;;
    esac ;;
  */commits/*)
    [ -s "$STUB_DIR/commit" ] || exit 1
    cat "$STUB_DIR/commit" ;;
  */actions/artifacts?*) cat "$STUB_DIR/artifacts" ;;
  */actions/runs/*/artifacts?*) cat "$STUB_DIR/markers" ;;
  */actions/runs/*) cat "$STUB_DIR/run-${url##*/}" ;;
  *) echo "unexpected gh call: $*" >&2; exit 1 ;;
esac
GH
chmod +x "$STUB_DIR/bin/gh"
export PATH="$STUB_DIR/bin:$PATH"

reset_fixtures() {
  printf '%s\n' "$SHA_A" > "$STUB_DIR/branch"
  printf '%s\n' "$SHA_A" > "$STUB_DIR/commit"
  printf 'behind 0\n' > "$STUB_DIR/compare"
  printf '101\n' > "$STUB_DIR/artifacts"
  printf '.github/workflows/on-milestone.yml push %s milestone/2026.07\n' "$SHA_A" > "$STUB_DIR/run-101"
  printf '%s\n' \
    "webapp-$SHA_A" \
    "webapp-$SHA_A.label.ms-2026.07.42" \
    "webapp-$SHA_A.sha256.$DIGEST" > "$STUB_DIR/markers"
}

# shellcheck disable=SC2163,SC2034
# "$@" carries VAR=val pairs the caller wants exported (SC2163 misreads it);
# RS_LOG/RS_OUT are results some suites read and others don't (SC2034).
run_step() { # <script> [ENV=val ...]
  local script="$1"; shift
  RS_OUT="$WORK/gh-out"
  : > "$RS_OUT"
  RS_EXIT=0
  (cd "$SANDBOX" && export GITHUB_OUTPUT="$RS_OUT" GITHUB_REPOSITORY=org/repo GH_TOKEN=x \
    GITHUB_STEP_SUMMARY="$WORK/summary" GITHUB_SERVER_URL=https://github.com "$@" \
    && bash -e "$script") > "$WORK/log" 2>&1 || RS_EXIT=$?
  RS_LOG="$WORK/log"
}
out_value() { grep "^${1}=" "$RS_OUT" | head -1 | cut -d= -f2-; }

## Resolve the commit to promote ---------------------------------------------
reset_fixtures
run_step "$RESOLVE" BRANCH=milestone/2026.07 COMMIT=
check "resolve: branch HEAD promoted by default" "$(out_value sha)" "$SHA_A"

# Only milestone branches produce promotable packages — the GitFlow branches
# this strategy removed must be refused outright.
for b in release/1.2.0 hotfix/1.0.1 develop main feature/x; do
  reset_fixtures
  run_step "$RESOLVE" BRANCH="$b" COMMIT=
  note "resolve: rejects $b" "$([ "$RS_EXIT" != 0 ] && echo yes || echo no)"
done

reset_fixtures
run_step "$RESOLVE" BRANCH='milestone/bad_name' COMMIT=
note "resolve: rejects a label-unsafe milestone name" "$([ "$RS_EXIT" != 0 ] && echo yes || echo no)"

reset_fixtures
: > "$STUB_DIR/branch"
run_step "$RESOLVE" BRANCH=milestone/gone COMMIT=
note "resolve: rejects a branch that does not exist" "$([ "$RS_EXIT" != 0 ] && echo yes || echo no)"

reset_fixtures
run_step "$RESOLVE" BRANCH=milestone/2026.07 COMMIT="$SHA_A"
check "resolve: explicit commit on the branch accepted" "$(out_value sha)" "$SHA_A"

# Promoting a commit that is not on the named milestone branch would let an
# operator ship bytes that were never part of the milestone.
reset_fixtures
printf '%s\n' "$SHA_B" > "$STUB_DIR/commit"
printf 'diverged 3\n' > "$STUB_DIR/compare"
run_step "$RESOLVE" BRANCH=milestone/2026.07 COMMIT="$SHA_B"
note "resolve: rejects a commit not contained in the branch" \
  "$([ "$RS_EXIT" != 0 ] && echo yes || echo no)"

reset_fixtures
run_step "$RESOLVE" BRANCH=milestone/2026.07 COMMIT='not-a-sha'
note "resolve: rejects a malformed commit input" "$([ "$RS_EXIT" != 0 ] && echo yes || echo no)"

reset_fixtures
: > "$STUB_DIR/commit"
run_step "$RESOLVE" BRANCH=milestone/2026.07 COMMIT="$SHA_B"
note "resolve: rejects a commit that does not exist" "$([ "$RS_EXIT" != 0 ] && echo yes || echo no)"

## Locate the verified package ------------------------------------------------
reset_fixtures
run_step "$LOCATE" SHA="$SHA_A"
check "locate: verified package found" "$RS_EXIT" "0"
check "locate: label from the marker" "$(out_value label)" "ms-2026.07.42"
check "locate: digest from the marker" "$(out_value package-sha256)" "$DIGEST"
check "locate: package artifact name" "$(out_value package-artifact)" "webapp-$SHA_A.pkg"
check "locate: producing run recorded for cross-run download" "$(out_value run-id)" "101"

reset_fixtures
printf '.github/workflows/evil.yml push %s milestone/2026.07\n' "$SHA_A" > "$STUB_DIR/run-101"
run_step "$LOCATE" SHA="$SHA_A"
note "locate: artifact from an untrusted workflow refused" \
  "$([ "$RS_EXIT" != 0 ] && echo yes || echo no)"

reset_fixtures
: > "$STUB_DIR/artifacts"
run_step "$LOCATE" SHA="$SHA_A"
note "locate: missing/expired package refused rather than rebuilt" \
  "$([ "$RS_EXIT" != 0 ] && echo yes || echo no)"

reset_fixtures
printf '%s\n' "webapp-$SHA_A" "webapp-$SHA_A.label.ms-2026.07.42" > "$STUB_DIR/markers"
run_step "$LOCATE" SHA="$SHA_A"
note "locate: package with no digest marker refused" \
  "$([ "$RS_EXIT" != 0 ] && echo yes || echo no)"

reset_fixtures
printf '%s\n' "webapp-$SHA_A" "webapp-$SHA_A.sha256.$DIGEST" > "$STUB_DIR/markers"
run_step "$LOCATE" SHA="$SHA_A"
note "locate: package with no label marker refused" \
  "$([ "$RS_EXIT" != 0 ] && echo yes || echo no)"

## Structural guarantee -------------------------------------------------------
# The strongest property of this workflow is what it does NOT contain: with no
# build or package job, "promotion silently rebuilt" is not a reachable state.
JOBS=$("$PY" -c "
import yaml,sys
wf = yaml.safe_load(open('.github/workflows/promote-staging.yml', encoding='utf-8'))
print(' '.join(sorted(wf['jobs'])))
")
check "promote-staging.yml contains only locate and deploy jobs" "$JOBS" "deploy locate"

# Checked against the parsed `uses:` values, not the raw text — the file
# mentions both workflows in prose, and a grep would score that as a call.
CALLS=$("$PY" -c "
import yaml
wf = yaml.safe_load(open('.github/workflows/promote-staging.yml', encoding='utf-8'))
print(' '.join(sorted(j['uses'] for j in wf['jobs'].values() if 'uses' in j)))
")
check "the only reusable workflow it calls is _deploy.yml" "$CALLS" "./.github/workflows/_deploy.yml"

finish
