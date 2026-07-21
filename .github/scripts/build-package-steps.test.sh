#!/usr/bin/env bash
# Tests for the _build.yml and _package.yml step scripts — extracted from the
# workflow YAML at test time (see test-lib.sh).
#
# Covered:
#   _build.yml    "Set build label"
#   _build.yml    "Verify the build is environment-agnostic"
#   _build.yml    "Write artifact manifest"
#   _package.yml  "Verify the downloaded build before sealing it"
#   _package.yml  "Write package metadata"
#   _package.yml  "Seal the package"
set -uo pipefail
cd "$(dirname "$0")/../.." || exit 1
source .github/scripts/test-lib.sh

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

LABEL_STEP=$(extract_step .github/workflows/_build.yml build 'Set build label')
AGNOSTIC=$(extract_step .github/workflows/_build.yml build 'Verify the build is environment-agnostic')
MANIFEST=$(extract_step .github/workflows/_build.yml build 'Write artifact manifest')
PRESEAL=$(extract_step .github/workflows/_package.yml package 'Verify the downloaded build before sealing it')
METADATA=$(extract_step .github/workflows/_package.yml package 'Write package metadata')
SEAL=$(extract_step .github/workflows/_package.yml package 'Seal the package')

SANDBOX="$WORK/sandbox"
mkdir -p "$SANDBOX"

# shellcheck disable=SC2163,SC2034
# "$@" carries VAR=val pairs the caller wants exported (SC2163 misreads it);
# RS_LOG/RS_OUT are results some suites read and others don't (SC2034).
run_step() { # <script> [ENV=val ...]
  local script="$1"; shift
  RS_OUT="$WORK/gh-out"
  : > "$RS_OUT"
  RS_EXIT=0
  (cd "$SANDBOX" && export GITHUB_OUTPUT="$RS_OUT" GITHUB_STEP_SUMMARY="$WORK/summary" \
    RUNNER_TEMP="$WORK/runner-temp" "$@" && bash -e "$script") > "$WORK/log" 2>&1 || RS_EXIT=$?
  RS_LOG="$WORK/log"
}
out_value() { grep "^${1}=" "$RS_OUT" | head -1 | cut -d= -f2-; }

mkdir -p "$WORK/runner-temp"

make_dist() { # [label]
  local label="${1:-ms-demo.3}"
  rm -rf "$SANDBOX/dist"
  mkdir -p "$SANDBOX/dist/assets"
  printf '<div id="root"></div>\n' > "$SANDBOX/dist/index.html"
  printf 'window.__RUNTIME_CONFIG__ = {};\n' > "$SANDBOX/dist/runtime-config.js"
  printf 'window.__BUILD_INFO__ = {\n  "label": "%s"\n};\n' "$label" > "$SANDBOX/dist/build-info.js"
  printf 'console.log(1)\n' > "$SANDBOX/dist/assets/app.js"
}

## Set build label ------------------------------------------------------------
run_step "$LABEL_STEP" INPUT_VERSION=ms-2026.07.42 RUN_NUMBER=7
check "label: the caller's version wins" "$(out_value value)" "ms-2026.07.42"

run_step "$LABEL_STEP" INPUT_VERSION= RUN_NUMBER=7
check "label: falls back to YYYYMMDD.run_number" "$(out_value value)" "$(date +'%Y%m%d').7"

## Verify the build is environment-agnostic -----------------------------------
make_dist "ms-demo.3"
run_step "$AGNOSTIC" BUILD_LABEL=ms-demo.3
check "agnostic: a well-formed build passes" "$RS_EXIT" "0"

# The runtime-config seam is what makes one artifact serve every environment;
# without it, every environment would fall back to build-time defaults.
make_dist "ms-demo.3"; rm "$SANDBOX/dist/runtime-config.js"
run_step "$AGNOSTIC" BUILD_LABEL=ms-demo.3
note "agnostic: build without a runtime-config seam refused" \
  "$([ "$RS_EXIT" != 0 ] && echo yes || echo no)"

# Without build-info.js the smoke test has nothing to assert, so every deploy
# would report green regardless of what shipped.
make_dist "ms-demo.3"; rm "$SANDBOX/dist/build-info.js"
run_step "$AGNOSTIC" BUILD_LABEL=ms-demo.3
note "agnostic: build without build-info.js refused" \
  "$([ "$RS_EXIT" != 0 ] && echo yes || echo no)"

# A stale build-info.js (write-build-info.mjs did not run, or did not receive
# BUILD_LABEL) would make the smoke test assert the wrong thing.
make_dist "0.0.0-local"
run_step "$AGNOSTIC" BUILD_LABEL=ms-demo.3
note "agnostic: build-info carrying the wrong label refused" \
  "$([ "$RS_EXIT" != 0 ] && echo yes || echo no)"

## Write artifact manifest ----------------------------------------------------
make_dist "ms-demo.3"
run_step "$MANIFEST"
check "manifest: written successfully" "$RS_EXIT" "0"
check "manifest: covers every file in the build" "$(wc -l < "$SANDBOX/dist/SHA256SUMS" | tr -d ' ')" "4"
note "manifest: does not include itself" \
  "$(grep -q 'SHA256SUMS' "$SANDBOX/dist/SHA256SUMS" && echo no || echo yes)"
note "manifest: verifies against the files it describes" \
  "$( (cd "$SANDBOX/dist" && sha256sum -c --quiet SHA256SUMS) && echo yes || echo no)"
note "manifest: covers the build identity, so the label cannot be swapped" \
  "$(grep -q 'build-info.js' "$SANDBOX/dist/SHA256SUMS" && echo yes || echo no)"
note "manifest: covers the runtime-config default" \
  "$(grep -q 'runtime-config.js' "$SANDBOX/dist/SHA256SUMS" && echo yes || echo no)"

# Re-running must be idempotent: the manifest is content-derived, so a rebuilt
# manifest over unchanged files is byte-identical.
BEFORE=$(sha256sum "$SANDBOX/dist/SHA256SUMS" | cut -d' ' -f1)
run_step "$MANIFEST"
check "manifest: regenerating over unchanged files is stable" \
  "$(sha256sum "$SANDBOX/dist/SHA256SUMS" | cut -d' ' -f1)" "$BEFORE"

## _package.yml pre-seal verification -----------------------------------------
# _package.yml works on site/, not dist/ (the artifact is downloaded there).
rm -rf "$SANDBOX/site" && cp -r "$SANDBOX/dist" "$SANDBOX/site"
run_step "$PRESEAL"
check "pre-seal: intact build accepted" "$RS_EXIT" "0"

printf 'tampered\n' >> "$SANDBOX/site/assets/app.js"
run_step "$PRESEAL"
note "pre-seal: build damaged between jobs refused" \
  "$([ "$RS_EXIT" != 0 ] && echo yes || echo no)"

rm -rf "$SANDBOX/site" && cp -r "$SANDBOX/dist" "$SANDBOX/site"
rm "$SANDBOX/site/SHA256SUMS"
run_step "$PRESEAL"
note "pre-seal: build with no manifest refused" \
  "$([ "$RS_EXIT" != 0 ] && echo yes || echo no)"

## Write package metadata -----------------------------------------------------
rm -rf "$SANDBOX/site" && cp -r "$SANDBOX/dist" "$SANDBOX/site"
run_step "$METADATA" LABEL=ms-demo.3 COMMIT=shaA BRANCH=milestone/demo REPOSITORY=org/repo \
  RUN_ID=101 RUN_ATTEMPT=1 WORKFLOW_REF=org/repo/.github/workflows/on-milestone.yml@refs/heads/milestone/demo
check "metadata: written successfully" "$RS_EXIT" "0"
check "metadata: records the label" "$(jq -r .label "$SANDBOX/metadata.json")" "ms-demo.3"
check "metadata: records the commit" "$(jq -r .commit "$SANDBOX/metadata.json")" "shaA"
check "metadata: records the originating branch" "$(jq -r .branch "$SANDBOX/metadata.json")" "milestone/demo"
check "metadata: declares its schema version" "$(jq -r .schemaVersion "$SANDBOX/metadata.json")" "1"
check "metadata: records the file count" "$(jq -r .fileCount "$SANDBOX/metadata.json")" "4"

# Branch names reach jq as arguments; a name containing JSON syntax must stay
# a string value rather than becoming structure.
run_step "$METADATA" LABEL='ms-x" , "injected": "yes' COMMIT=shaA BRANCH=milestone/demo \
  REPOSITORY=org/repo RUN_ID=101 RUN_ATTEMPT=1 WORKFLOW_REF=x
note "metadata: an injection attempt stays inside a string value" \
  "$(jq -e 'has("injected") | not' "$SANDBOX/metadata.json" > /dev/null && echo yes || echo no)"

## Seal the package -----------------------------------------------------------
run_step "$METADATA" LABEL=ms-demo.3 COMMIT=shaA BRANCH=milestone/demo REPOSITORY=org/repo \
  RUN_ID=101 RUN_ATTEMPT=1 WORKFLOW_REF=x
run_step "$SEAL" ARTIFACT=webapp-shaA
check "seal: package produced" "$RS_EXIT" "0"
check "seal: artifact name gets the .pkg suffix" "$(out_value artifact)" "webapp-shaA.pkg"
check "seal: digest is a sha256 hex string" \
  "$(printf '%s' "$(out_value sha256)" | grep -cE '^[0-9a-f]{64}$')" "1"
check "seal: reported digest matches the archive on disk" \
  "$(sha256sum "$SANDBOX/webapp-shaA.tar.gz" | cut -d' ' -f1)" "$(out_value sha256)"

# Reproducibility is what makes the digest meaningful: the same inputs must
# seal to the same bytes, or the digest would change for reasons unrelated to
# the application.
FIRST=$(out_value sha256)
sleep 1
run_step "$SEAL" ARTIFACT=webapp-shaA
check "seal: sealing the same inputs again yields the same digest" "$(out_value sha256)" "$FIRST"

# And the archive must actually contain what the deploy path expects.
rm -rf "$WORK/unseal" && mkdir -p "$WORK/unseal"
tar -xzf "$SANDBOX/webapp-shaA.tar.gz" -C "$WORK/unseal"
note "seal: archive contains site/" "$([ -d "$WORK/unseal/site" ] && echo yes || echo no)"
note "seal: archive contains metadata.json" "$([ -f "$WORK/unseal/metadata.json" ] && echo yes || echo no)"
note "seal: sealed site still verifies against its manifest" \
  "$( (cd "$WORK/unseal/site" && sha256sum -c --quiet SHA256SUMS) && echo yes || echo no)"

finish
