#!/usr/bin/env bash
# Tests for the PROD promotion gates in on-main.yml — the steps that decide
# whether bytes may reach production. Extracted from the workflow YAML at test
# time (see test-lib.sh) and run against a real git fixture plus a stubbed gh,
# so the exact CI bash is exercised.
#
# The four preconditions under test:
#   1. the package originated from a milestone branch  (provenance + prefix)
#   2. its commit exists in main                       (ancestry)
#   3. it was already validated in STG                 (build/stg/<label> tag)
#   4. its label and digest are resolvable             (markers)
set -uo pipefail
cd "$(dirname "$0")/../.." || exit 1
source .github/scripts/test-lib.sh

REPO_ROOT=$PWD
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

CANDIDATE=$(extract_step .github/workflows/on-main.yml prepare 'Identify the candidate commit')
ANCESTRY=$(extract_step .github/workflows/on-main.yml prepare 'Gate 2 — the commit exists in main')
GATES=$(extract_step .github/workflows/on-main.yml prepare 'Gate 1 & 3 — provenance and staging validation')

# --- fixture repository ------------------------------------------------------
# main ──c1──────────────M   (M = merge commit, second parent = milestone head)
#          \            /
#           c2──c3─────/     (milestone/demo, height 3 → label ms-demo.3)
FIXTURE="$WORK/repo"
git init -q -b main "$FIXTURE"
(
  cd "$FIXTURE" || exit 1
  git config user.email t@t && git config user.name t
  echo 1 > f && git add f && git commit -qm c1
  git checkout -q -b milestone/demo
  echo 2 > f && git commit -qam c2
  echo 3 > f && git commit -qam c3
  git checkout -q main
  git merge -q --no-ff milestone/demo -m "Merge pull request #1 from org/milestone/demo"
  # STG deployment tag: written only after a green staging smoke test.
  git tag build/stg/ms-demo.3 milestone/demo
  # The gates compare against origin/main, which a real checkout provides.
  git update-ref refs/remotes/origin/main HEAD
)
MERGE_SHA=$(git -C "$FIXTURE" rev-parse main)
MS_HEAD=$(git -C "$FIXTURE" rev-parse milestone/demo)
# The scripts source .github/scripts/* relative to the working directory.
mkdir -p "$FIXTURE/.github"
cp -r "$REPO_ROOT/.github/scripts" "$FIXTURE/.github/scripts"

# --- gh stub -----------------------------------------------------------------
# Serves the same fixtures find-verified-artifact.test.sh uses:
#   $STUB_DIR/artifacts   candidate run ids (newest first)
#   $STUB_DIR/run-<id>    "<workflow-path> <event> <head-sha> <head-branch>"
#   $STUB_DIR/markers     artifact names of the producing run
STUB_DIR="$WORK/stub"
mkdir -p "$STUB_DIR/bin"
export STUB_DIR
cat > "$STUB_DIR/bin/gh" <<'GH'
#!/usr/bin/env bash
url="$2"
case "$url" in
  */actions/artifacts?*) cat "$STUB_DIR/artifacts" ;;
  */actions/runs/*/artifacts?*) cat "$STUB_DIR/markers" ;;
  */actions/runs/*) cat "$STUB_DIR/run-${url##*/}" ;;
  *) echo "unexpected gh call: $*" >&2; exit 1 ;;
esac
GH
chmod +x "$STUB_DIR/bin/gh"
export PATH="$STUB_DIR/bin:$PATH"

reset_fixtures() {
  printf '101\n' > "$STUB_DIR/artifacts"
  printf '.github/workflows/on-milestone.yml push %s milestone/demo\n' "$MS_HEAD" > "$STUB_DIR/run-101"
  printf '%s\n' \
    "webapp-$MS_HEAD" \
    "webapp-$MS_HEAD.label.ms-demo.3" \
    "webapp-$MS_HEAD.sha256.$(printf 'a%.0s' {1..64})" > "$STUB_DIR/markers"
}

# shellcheck disable=SC2163,SC2034
# "$@" carries VAR=val pairs the caller wants exported (SC2163 misreads it);
# RS_LOG/RS_OUT are results some suites read and others don't (SC2034).
run_step() { # <script> [ENV=val ...]
  local script="$1"; shift
  RS_OUT="$WORK/gh-out"
  : > "$RS_OUT"
  RS_EXIT=0
  (cd "$FIXTURE" && export GITHUB_OUTPUT="$RS_OUT" GITHUB_REPOSITORY=org/repo GH_TOKEN=x "$@" \
    && bash -e "$script") > "$WORK/log" 2>&1 || RS_EXIT=$?
  RS_LOG="$WORK/log"
}
out_value() { grep "^${1}=" "$RS_OUT" | head -1 | cut -d= -f2-; }

## Identify the candidate commit ---------------------------------------------
run_step "$CANDIDATE" EVENT=push GITHUB_SHA="$MERGE_SHA" LABEL= \
  COMMIT_MESSAGE='Merge pull request #1 from org/milestone/demo'
check "push: candidate is the merge commit's second parent" "$(out_value sha)" "$MS_HEAD"
check "push: milestone name captured for the release title" "$(out_value milestone)" "demo"

# A squash or rebase merge destroys the link to the package DEV and STG ran.
# That must be a hard error, never a silent rebuild of untested source.
run_step "$CANDIDATE" EVENT=push GITHUB_SHA="$MS_HEAD" LABEL= COMMIT_MESSAGE='Ship it (#12)'
note "push: non-merge commit refused (squash/rebase merge)" \
  "$([ "$RS_EXIT" != 0 ] && echo yes || echo no)"
note "push: the refusal explains the merge-commit requirement" \
  "$(grep -q 'merge commits only' "$RS_LOG" && echo yes || echo no)"

run_step "$CANDIDATE" EVENT=workflow_dispatch LABEL=ms-demo.3 GITHUB_SHA="$MERGE_SHA" COMMIT_MESSAGE=
check "rollback: label resolves via its stg tag" "$(out_value sha)" "$MS_HEAD"

run_step "$CANDIDATE" EVENT=workflow_dispatch LABEL=ms-nope.9 GITHUB_SHA="$MERGE_SHA" COMMIT_MESSAGE=
note "rollback: unknown label refused" "$([ "$RS_EXIT" != 0 ] && echo yes || echo no)"

## Gate 2 — ancestry ----------------------------------------------------------
run_step "$ANCESTRY" SHA="$MS_HEAD"
check "gate 2: a commit contained in main passes" "$RS_EXIT" "0"

# A commit that exists but was never merged must not reach production, even
# though a tag could point at it.
ORPHAN=$(cd "$FIXTURE" && git commit-tree -p "$MS_HEAD" -m orphan "$(git rev-parse 'milestone/demo^{tree}')")
run_step "$ANCESTRY" SHA="$ORPHAN"
note "gate 2: a commit not contained in main is refused" \
  "$([ "$RS_EXIT" != 0 ] && echo yes || echo no)"

## Gates 1 & 3 — provenance and staging validation ---------------------------
reset_fixtures
run_step "$GATES" SHA="$MS_HEAD"
check "gates: verified milestone package promotes" "$RS_EXIT" "0"
check "gates: label resolved from the marker" "$(out_value label)" "ms-demo.3"
check "gates: package artifact name resolved" "$(out_value package-artifact)" "webapp-$MS_HEAD.pkg"
check "gates: digest resolved from the marker" "$(out_value package-sha256)" "$(printf 'a%.0s' {1..64})"

# Gate 1: the artifact must come from the milestone pipeline, on a milestone
# branch. A right-named artifact from anywhere else is refused — and for prod
# the failure is hard, never a fallback.
reset_fixtures
printf '.github/workflows/evil.yml push %s milestone/demo\n' "$MS_HEAD" > "$STUB_DIR/run-101"
run_step "$GATES" SHA="$MS_HEAD"
note "gate 1: artifact from an untrusted workflow refused" \
  "$([ "$RS_EXIT" != 0 ] && echo yes || echo no)"
note "gate 1: refusal warns about possible tampering" \
  "$(grep -q 'tampering' "$RS_LOG" && echo yes || echo no)"

reset_fixtures
printf '.github/workflows/on-milestone.yml push %s feature/sneaky\n' "$MS_HEAD" > "$STUB_DIR/run-101"
run_step "$GATES" SHA="$MS_HEAD"
note "gate 1: artifact built off a non-milestone branch refused" \
  "$([ "$RS_EXIT" != 0 ] && echo yes || echo no)"

reset_fixtures
: > "$STUB_DIR/artifacts"
run_step "$GATES" SHA="$MS_HEAD"
note "gate 1: no package at all refused (expired retention)" \
  "$([ "$RS_EXIT" != 0 ] && echo yes || echo no)"
note "gate 1: expiry message tells the operator how to recover" \
  "$(grep -q 'Push to the milestone branch' "$RS_LOG" && echo yes || echo no)"

# Gate 3: "a package exists" is not "staging tested it" — the artifact is
# uploaded at build time, long before any stg deploy.
reset_fixtures
(cd "$FIXTURE" && git tag -d build/stg/ms-demo.3 > /dev/null)
run_step "$GATES" SHA="$MS_HEAD"
note "gate 3: package never deployed to staging refused" \
  "$([ "$RS_EXIT" != 0 ] && echo yes || echo no)"
(cd "$FIXTURE" && git tag build/stg/ms-demo.3 milestone/demo)

# A staging tag for a DIFFERENT label means staging validated other bytes.
reset_fixtures
(cd "$FIXTURE" && git tag -d build/stg/ms-demo.3 > /dev/null && git tag build/stg/ms-demo.2 milestone/demo)
run_step "$GATES" SHA="$MS_HEAD"
note "gate 3: staging tag for a different label refused" \
  "$([ "$RS_EXIT" != 0 ] && echo yes || echo no)"
(cd "$FIXTURE" && git tag -d build/stg/ms-demo.2 > /dev/null && git tag build/stg/ms-demo.3 milestone/demo)

# Gate 4: without markers the package cannot be pinned.
reset_fixtures
printf '%s\n' "webapp-$MS_HEAD" > "$STUB_DIR/markers"
run_step "$GATES" SHA="$MS_HEAD"
note "gate 4: package with no label/digest marker refused" \
  "$([ "$RS_EXIT" != 0 ] && echo yes || echo no)"

reset_fixtures
printf '%s\n' "webapp-$MS_HEAD" "webapp-$MS_HEAD.label.ms-demo.3" > "$STUB_DIR/markers"
run_step "$GATES" SHA="$MS_HEAD"
note "gate 4: package with a label but no digest refused" \
  "$([ "$RS_EXIT" != 0 ] && echo yes || echo no)"

finish
