#!/usr/bin/env bash
# Tests for the _deploy.yml step scripts — extracted from the workflow YAML at
# test time (see test-lib.sh), so this exercises the exact bash CI runs.
#
# Covered:
#   "Verify package digest"           digest pinning + package path derivation
#   "Unseal and verify contents"      manifest + metadata gates
#   "Resolve deployment target"       credential/slot/URL preconditions
set -uo pipefail
cd "$(dirname "$0")/../.." || exit 1
source .github/scripts/test-lib.sh

REPO_ROOT=$PWD
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

VERIFY=$(extract_step .github/workflows/_deploy.yml deploy 'Verify package digest')
UNSEAL=$(extract_step .github/workflows/_deploy.yml deploy 'Unseal and verify contents')
TARGET=$(extract_step .github/workflows/_deploy.yml deploy 'Resolve deployment target')

SANDBOX="$WORK/sandbox"
mkdir -p "$SANDBOX/.github"
cp -r "$REPO_ROOT/.github/scripts" "$SANDBOX/.github/scripts"

# --- fixture package ---------------------------------------------------------
# Mirrors exactly what _package.yml seals: metadata.json + site/ (with the
# manifest _build.yml wrote).
build_package() { # <artifact-name> <label> <commit> <branch>
  local name="$1" label="$2" commit="$3" branch="$4"
  local stage="$WORK/stage"
  rm -rf "$stage"
  mkdir -p "$stage/site/assets"
  printf '<div id="root"></div>\n' > "$stage/site/index.html"
  printf 'window.__RUNTIME_CONFIG__ = {};\n' > "$stage/site/runtime-config.js"
  printf 'window.__BUILD_INFO__ = { "label": "%s" };\n' "$label" > "$stage/site/build-info.js"
  printf 'console.log(1)\n' > "$stage/site/assets/app.js"
  (cd "$stage/site" && find . -type f ! -name SHA256SUMS -print0 | sort -z | xargs -0 sha256sum > SHA256SUMS)
  jq -n --arg l "$label" --arg c "$commit" --arg b "$branch" \
    '{schemaVersion: 1, label: $l, commit: $c, branch: $b}' > "$stage/metadata.json"
  mkdir -p "$RUNNER_TEMP_DIR/pkg"
  (cd "$stage" && tar -czf "$RUNNER_TEMP_DIR/pkg/$name.tar.gz" metadata.json site)
}

RUNNER_TEMP_DIR="$WORK/runner-temp"
mkdir -p "$RUNNER_TEMP_DIR"

# shellcheck disable=SC2163,SC2034
# "$@" carries VAR=val pairs the caller wants exported (SC2163 misreads it);
# RS_LOG/RS_OUT are results some suites read and others don't (SC2034).
run_step() { # <script> [ENV=val ...]
  local script="$1"; shift
  RS_ENV="$WORK/gh-env"
  RS_OUT="$WORK/gh-out"
  : > "$RS_ENV"
  : > "$RS_OUT"
  RS_EXIT=0
  (cd "$SANDBOX" && export GITHUB_ENV="$RS_ENV" GITHUB_OUTPUT="$RS_OUT" \
    RUNNER_TEMP="$RUNNER_TEMP_DIR" "$@" && bash -e "$script") > "$WORK/log" 2>&1 || RS_EXIT=$?
  RS_LOG="$WORK/log"
}
env_value() { grep "^${1}=" "$RS_ENV" | head -1 | cut -d= -f2-; }
out_value() { grep "^${1}=" "$RS_OUT" | head -1 | cut -d= -f2-; }

## Verify package digest ------------------------------------------------------
build_package "webapp-shaA" "ms-demo.3" "shaA" "milestone/demo"
GOOD=$(sha256sum "$RUNNER_TEMP_DIR/pkg/webapp-shaA.tar.gz" | cut -d' ' -f1)

run_step "$VERIFY" EXPECTED="$GOOD" ARTIFACT="webapp-shaA.pkg"
check "digest step: matching package accepted" "$RS_EXIT" "0"
check "digest step: derives the archive path from the .pkg artifact name" \
  "$(basename "$(env_value package)")" "webapp-shaA.tar.gz"

run_step "$VERIFY" EXPECTED="$(printf '0%.0s' {1..64})" ARTIFACT="webapp-shaA.pkg"
note "digest step: mismatched digest refused" "$([ "$RS_EXIT" != 0 ] && echo yes || echo no)"

run_step "$VERIFY" EXPECTED="$GOOD" ARTIFACT="webapp-missing.pkg"
note "digest step: absent archive refused" "$([ "$RS_EXIT" != 0 ] && echo yes || echo no)"

## Unseal and verify contents -------------------------------------------------
export package="$RUNNER_TEMP_DIR/pkg/webapp-shaA.tar.gz"

run_step "$UNSEAL" package="$package" EXPECTED_LABEL="ms-demo.3" EXPECTED_SHA="shaA" MILESTONE_ONLY=false
check "unseal: verified package accepted" "$RS_EXIT" "0"
note "unseal: exports the site directory for later steps" \
  "$([ -f "$(env_value site)/index.html" ] && echo yes || echo no)"

run_step "$UNSEAL" package="$package" EXPECTED_LABEL="ms-demo.3" EXPECTED_SHA="shaA" MILESTONE_ONLY=true
check "unseal: milestone-only accepted for a milestone-built package" "$RS_EXIT" "0"

run_step "$UNSEAL" package="$package" EXPECTED_LABEL="ms-other.9" EXPECTED_SHA="shaA" MILESTONE_ONLY=false
note "unseal: label disagreement refused" "$([ "$RS_EXIT" != 0 ] && echo yes || echo no)"

run_step "$UNSEAL" package="$package" EXPECTED_LABEL="ms-demo.3" EXPECTED_SHA="shaZ" MILESTONE_ONLY=false
note "unseal: commit disagreement refused" "$([ "$RS_EXIT" != 0 ] && echo yes || echo no)"

# The prod path's re-assertion of gate 1, made from the package's own metadata
# rather than from the caller's word.
build_package "webapp-shaB" "ms-demo.3" "shaB" "feature/sneaky"
run_step "$UNSEAL" package="$RUNNER_TEMP_DIR/pkg/webapp-shaB.tar.gz" \
  EXPECTED_LABEL="ms-demo.3" EXPECTED_SHA="shaB" MILESTONE_ONLY=true
note "unseal: non-milestone package refused when milestone-only is set" \
  "$([ "$RS_EXIT" != 0 ] && echo yes || echo no)"

# An archive that is not one of ours must not be unpacked over a live site.
tar -czf "$RUNNER_TEMP_DIR/pkg/bogus.tar.gz" -C "$WORK" stage/metadata.json 2> /dev/null || true
printf 'x\n' > "$WORK/loose.txt"
tar -czf "$RUNNER_TEMP_DIR/pkg/loose.tar.gz" -C "$WORK" loose.txt
run_step "$UNSEAL" package="$RUNNER_TEMP_DIR/pkg/loose.tar.gz" \
  EXPECTED_LABEL="ms-demo.3" EXPECTED_SHA="shaA" MILESTONE_ONLY=false
note "unseal: archive without a site/ directory refused" \
  "$([ "$RS_EXIT" != 0 ] && echo yes || echo no)"

# Tampering inside the sealed archive is caught by the manifest, independently
# of the archive digest.
TAMPER="$WORK/tamper"
rm -rf "$TAMPER"; mkdir -p "$TAMPER"
tar -xzf "$RUNNER_TEMP_DIR/pkg/webapp-shaA.tar.gz" -C "$TAMPER"
printf 'evil()\n' >> "$TAMPER/site/assets/app.js"
(cd "$TAMPER" && tar -czf "$RUNNER_TEMP_DIR/pkg/tampered.tar.gz" metadata.json site)
run_step "$UNSEAL" package="$RUNNER_TEMP_DIR/pkg/tampered.tar.gz" \
  EXPECTED_LABEL="ms-demo.3" EXPECTED_SHA="shaA" MILESTONE_ONLY=false
note "unseal: file tampered inside the archive refused" \
  "$([ "$RS_EXIT" != 0 ] && echo yes || echo no)"

## Resolve deployment target --------------------------------------------------
# az is stubbed: these assertions are about the workflow's preconditions and
# branching, not about Azure.
STUB_DIR="$WORK/stub"; mkdir -p "$STUB_DIR/bin"
cat > "$STUB_DIR/bin/az" <<'AZ'
#!/usr/bin/env bash
echo "app.azurewebsites.net"
AZ
chmod +x "$STUB_DIR/bin/az"
export PATH="$STUB_DIR/bin:$PATH"

BASE=(APP=my-app RG=my-rg SLOT= STAGING_SLOT= SITE_URL= OIDC= SWAP=false PUBLISH_PROFILE=)

run_step "$TARGET" "${BASE[@]}" OIDC=client-id
check "target: OIDC path resolves" "$RS_EXIT" "0"
check "target: reports oidc auth when a client id is present" "$(out_value auth)" "oidc"
check "target: queries the hostname from Azure" "$(out_value live-url)" "https://app.azurewebsites.net"

run_step "$TARGET" "${BASE[@]}" PUBLISH_PROFILE=profile SITE_URL=https://example.com
check "target: publish-profile fallback resolves" "$RS_EXIT" "0"
check "target: reports publish-profile auth" "$(out_value auth)" "publish-profile"

# Without az there is no way to discover the hostname, so the environment must
# state it — otherwise the smoke test would have nothing to check.
run_step "$TARGET" "${BASE[@]}" PUBLISH_PROFILE=profile
note "target: publish-profile without SITE_URL refused" \
  "$([ "$RS_EXIT" != 0 ] && echo yes || echo no)"

run_step "$TARGET" "${BASE[@]}"
note "target: no credential at all refused" "$([ "$RS_EXIT" != 0 ] && echo yes || echo no)"

run_step "$TARGET" "${BASE[@]}" APP= OIDC=client-id
note "target: missing APP_SERVICE_NAME refused" "$([ "$RS_EXIT" != 0 ] && echo yes || echo no)"

# Blue/green needs the Azure CLI (for the swap) and a slot to swap from.
run_step "$TARGET" "${BASE[@]}" SWAP=true PUBLISH_PROFILE=profile SITE_URL=https://example.com STAGING_SLOT=staging
note "target: slot-swap without OIDC refused" "$([ "$RS_EXIT" != 0 ] && echo yes || echo no)"

run_step "$TARGET" "${BASE[@]}" SWAP=true OIDC=client-id
note "target: slot-swap without STAGING_SLOT refused" "$([ "$RS_EXIT" != 0 ] && echo yes || echo no)"

run_step "$TARGET" "${BASE[@]}" SWAP=true OIDC=client-id STAGING_SLOT=staging RG=
note "target: slot-swap without RESOURCE_GROUP refused" "$([ "$RS_EXIT" != 0 ] && echo yes || echo no)"

run_step "$TARGET" "${BASE[@]}" SWAP=true OIDC=client-id STAGING_SLOT=staging
check "target: blue/green deploys to the staging slot" "$(out_value target-slot)" "staging"
check "target: blue/green resolves a staging URL to smoke test first" \
  "$(out_value staging-url)" "https://app.azurewebsites.net"

run_step "$TARGET" "${BASE[@]}" OIDC=client-id SLOT=fieldcompanion
check "target: non-swap deploys to the environment's own slot" "$(out_value target-slot)" "fieldcompanion"

# A gateway or custom domain in front of the site takes precedence over the
# App Service hostname.
run_step "$TARGET" "${BASE[@]}" OIDC=client-id SITE_URL=https://app.example.com
check "target: SITE_URL overrides the queried hostname" "$(out_value live-url)" "https://app.example.com"

finish
