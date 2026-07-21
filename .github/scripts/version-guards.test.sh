#!/usr/bin/env bash
# Tests for every branch/label validation gate in the pipeline — the scripts
# are extracted from the workflow YAML at test time (see test-lib.sh), so this
# exercises the exact bash CI runs.
#
# Covered:
#   on-pr.yml            "Enforce milestone source"
#   on-milestone.yml     "Derive label from the commit"
#   on-main.yml          "Validate dispatch"
set -euo pipefail
cd "$(dirname "$0")/../.." || exit 1
source .github/scripts/test-lib.sh

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

# Fixture repo with 3 commits — the derive step embeds the commit height
# (git rev-list --count HEAD) in the label.
FIXTURE="$WORK/repo"
git init -q "$FIXTURE"
(
  cd "$FIXTURE" || exit 1
  git config user.email t@t && git config user.name t
  for i in 1 2 3; do
    echo "$i" > f && git add f && git commit -qm "c$i"
  done
)

# shellcheck disable=SC2163,SC2034
# "$@" carries VAR=val pairs the caller wants exported (SC2163 misreads it);
# RS_LOG/RS_OUT are results some suites read and others don't (SC2034).
run_step() { # <script> [ENV=val ...]; sets RS_EXIT, RS_OUT (outputs file), RS_LOG
  local script="$1"; shift
  RS_OUT="$WORK/gh-out"
  : > "$RS_OUT"
  RS_EXIT=0
  (cd "$FIXTURE" && export GITHUB_OUTPUT="$RS_OUT" "$@" && bash -e "$script") > "$WORK/log" 2>&1 || RS_EXIT=$?
  RS_LOG="$WORK/log"
}

out_value() { grep "^${1}=" "$RS_OUT" | head -1 | cut -d= -f2-; }

## on-pr guard ---------------------------------------------------------------
GUARD=$(extract_step .github/workflows/on-pr.yml guard-main-source 'Enforce milestone source')

for ref in milestone/2026.07 milestone/checkout-revamp milestone/1.4.0 milestone/x; do
  run_step "$GUARD" HEAD_REF="$ref"
  check "guard allows $ref" "$RS_EXIT" "0"
done

# The GitFlow branches this strategy removes must not sneak into main, and a
# name that cannot become a label must be caught before the merge rather than
# after it (when the milestone pipeline would fail with the branch already on
# main).
for ref in release/1.2.0 hotfix/1.2.3 support/9.9.9 develop feature/foo main milestone/bad_name 'milestone/has space' milestone/; do
  run_step "$GUARD" HEAD_REF="$ref"
  note "guard rejects $ref" "$([ "$RS_EXIT" != 0 ] && echo yes || echo no)"
done

## on-milestone derive -------------------------------------------------------
DERIVE=$(extract_step .github/workflows/on-milestone.yml prepare 'Derive label from the commit')

run_step "$DERIVE" REF=milestone/2026.07
check "derive: ms-<name>.<height>" "$(out_value value)" "ms-2026.07.3"

run_step "$DERIVE" REF=milestone/checkout-revamp
check "derive: named milestones supported" "$(out_value value)" "ms-checkout-revamp.3"

run_step "$DERIVE" REF=milestone/1.4.0
check "derive: semver-shaped milestones supported" "$(out_value value)" "ms-1.4.0.3"

# The dispatch form's branch selector defaults to the repo default branch —
# a mis-set selector must fail fast rather than build the wrong ref.
run_step "$DERIVE" REF=main
note "derive rejects a non-milestone branch (dispatch selector trap)" \
  "$([ "$RS_EXIT" != 0 ] && echo yes || echo no)"
run_step "$DERIVE" REF=develop
note "derive rejects develop (branch model no longer has one)" \
  "$([ "$RS_EXIT" != 0 ] && echo yes || echo no)"
run_step "$DERIVE" REF=release/1.2.0
note "derive rejects release branches" "$([ "$RS_EXIT" != 0 ] && echo yes || echo no)"

# Labels become artifact names, marker names, and git tags.
run_step "$DERIVE" REF='milestone/bad_name'
note "derive rejects label-unsafe characters" "$([ "$RS_EXIT" != 0 ] && echo yes || echo no)"
run_step "$DERIVE" REF='milestone/'
note "derive rejects an empty milestone name" "$([ "$RS_EXIT" != 0 ] && echo yes || echo no)"

## on-main Validate dispatch -------------------------------------------------
VALIDATE=$(extract_step .github/workflows/on-main.yml prepare 'Validate dispatch')

run_step "$VALIDATE" REF=refs/heads/main LABEL=ms-2026.07.42
check "dispatch from main with a label allowed" "$RS_EXIT" "0"

run_step "$VALIDATE" REF=refs/heads/milestone/2026.07 LABEL=ms-2026.07.42
note "dispatch from a non-main ref rejected" "$([ "$RS_EXIT" != 0 ] && echo yes || echo no)"

run_step "$VALIDATE" REF=refs/heads/main LABEL='ms-2026.07.42; rm -rf /'
note "dispatch with a label-unsafe value rejected" "$([ "$RS_EXIT" != 0 ] && echo yes || echo no)"

run_step "$VALIDATE" REF=refs/heads/main LABEL=''
note "dispatch with an empty label rejected" "$([ "$RS_EXIT" != 0 ] && echo yes || echo no)"

finish
