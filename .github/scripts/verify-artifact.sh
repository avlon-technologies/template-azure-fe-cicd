#!/usr/bin/env bash
# Artifact integrity checks for the deploy path — this template's replacement
# for container-image digest pinning.
#
# The source template (Azure Container Apps) could pin an immutable
# sha256 image digest and have the platform guarantee the bytes. Deploying a
# static bundle to App Service has no such platform primitive, so the same
# guarantee is reconstructed here, in code that runs before every deploy:
#
#   verify_package_digest  the .tar.gz is byte-for-byte the one _package.yml
#                          recorded (defeats a swapped artifact upload)
#   verify_manifest        every extracted file matches SHA256SUMS, which is
#                          the subject of the build-provenance attestation
#                          (defeats a tampered file inside the archive)
#   validate_metadata      the package's own metadata agrees with what the
#                          promotion path resolved (defeats a right-named
#                          artifact carrying a different build)
#   apply_runtime_config   writes the one environment-specific file and then
#                          proves nothing else moved
#
# Every function prints a ::error:: and returns non-zero on failure; callers
# run under `set -e` and stop before touching Azure.
#
# Tests: .github/scripts/verify-artifact.test.sh (run on every PR by the
# "Test workflow scripts" job in on-pr.yml).

# The single file a deploy is permitted to change. Kept as a constant because
# both the writer and the assertion below must agree, and a typo in either
# would silently weaken the check.
RUNTIME_CONFIG_FILE="runtime-config.js"

# verify_package_digest <tarball> <expected-hex>
# Confirms the archive is the exact bytes recorded by the producing run's
# .sha256.<hex> marker.
verify_package_digest() {
  local tarball="$1" expected="$2" actual
  if [ ! -f "$tarball" ]; then
    echo "::error::Package $tarball is missing — the artifact download did not produce the expected file."
    return 1
  fi
  if [[ ! "$expected" =~ ^[0-9a-f]{64}$ ]]; then
    echo "::error::Expected package digest '$expected' is not a 64-character sha256 hex string — refusing to deploy an unpinned artifact."
    return 1
  fi
  actual=$(sha256sum "$tarball" | cut -d' ' -f1)
  if [ "$actual" != "$expected" ]; then
    echo "::error::Package digest mismatch for $tarball: expected $expected, got $actual. The artifact does not match the digest its producing run recorded — refusing to deploy."
    return 1
  fi
  echo "Package digest verified: $actual"
}

# verify_manifest <dir>
# Re-hashes every extracted file against the SHA256SUMS shipped inside the
# artifact. SHA256SUMS is the attestation subject, so a pass here plus a
# successful `gh attestation verify` means the deployed bytes are the bytes
# the trusted build produced.
verify_manifest() {
  local dir="$1"
  if [ ! -f "$dir/SHA256SUMS" ]; then
    echo "::error::No SHA256SUMS in $dir — this artifact predates manifest generation or was not produced by _build.yml. Refusing to deploy unverifiable bytes."
    return 1
  fi
  if ! (cd "$dir" && sha256sum -c --quiet SHA256SUMS); then
    echo "::error::Checksum verification failed in $dir — at least one file does not match the manifest the build signed. Refusing to deploy."
    return 1
  fi
  echo "Manifest verified: $(wc -l < "$dir/SHA256SUMS") files match SHA256SUMS."
}

# validate_metadata <metadata-file> <expected-label> <expected-sha> [branch-prefix]
# The package carries its own claim about what it is; the promotion path
# resolved the same facts independently from markers, tags, and git. They must
# agree — a disagreement means the artifact is not the one that was verified.
validate_metadata() {
  local file="$1" expected_label="$2" expected_sha="$3" branch_prefix="${4:-}"
  local label commit branch schema
  if [ ! -f "$file" ]; then
    echo "::error::No metadata.json in the package — cannot confirm what this artifact contains. Refusing to deploy."
    return 1
  fi
  if ! jq -e . "$file" > /dev/null 2>&1; then
    echo "::error::metadata.json is not valid JSON — refusing to deploy."
    return 1
  fi
  schema=$(jq -r '.schemaVersion // empty' "$file")
  if [ "$schema" != "1" ]; then
    echo "::error::metadata.json declares schemaVersion '$schema'; this pipeline understands version 1. Re-package on the milestone branch."
    return 1
  fi
  label=$(jq -r '.label // empty' "$file")
  commit=$(jq -r '.commit // empty' "$file")
  branch=$(jq -r '.branch // empty' "$file")
  if [ "$label" != "$expected_label" ]; then
    echo "::error::Package metadata says label '$label' but this deploy resolved '$expected_label'. The artifact is not the build that was validated — refusing to deploy."
    return 1
  fi
  if [ "$commit" != "$expected_sha" ]; then
    echo "::error::Package metadata says commit '$commit' but this deploy resolved '$expected_sha'. Refusing to deploy."
    return 1
  fi
  if [ -n "$branch_prefix" ] && [ "${branch#"$branch_prefix"}" = "$branch" ]; then
    echo "::error::Package metadata says it was built on branch '$branch', which is not a '$branch_prefix*' branch. Only milestone builds may be promoted — refusing to deploy."
    return 1
  fi
  echo "Metadata validated: label '$label', commit $commit, branch '$branch'."
}

# apply_runtime_config <dir> <json>
# Writes the environment's configuration as the artifact's single mutable
# file, then proves that is the only thing that changed.
#
# This is the one deliberate deviation from byte-identical deploys, and the
# assertion below is what keeps it honest: if a future change ever started
# rewriting anything else (an injected script tag, a patched asset), the
# deploy fails instead of shipping quietly.
apply_runtime_config() {
  local dir="$1" json="$2" changed count
  if [ -z "$json" ]; then
    echo "::error::No runtime configuration supplied. Set RUNTIME_CONFIG_JSON on this GitHub environment — the artifact's default config is for local development only and must never reach a deployed environment."
    return 1
  fi
  if ! jq -e 'type == "object"' <<< "$json" > /dev/null 2>&1; then
    echo "::error::RUNTIME_CONFIG_JSON is not a JSON object. Expected e.g. {\"PUBLIC_API_BASE_URL\":\"https://api.example.com\"}."
    return 1
  fi
  if [ ! -f "$dir/$RUNTIME_CONFIG_FILE" ]; then
    echo "::error::The artifact contains no $RUNTIME_CONFIG_FILE to replace — the app would fall back to build-time defaults in every environment. Refusing to deploy."
    return 1
  fi

  # jq renders the value, so the environment variable is never concatenated
  # into executable JavaScript — the same injection-safety rule the workflows
  # follow for shell.
  {
    printf '%s\n' "// Written by .github/workflows/_deploy.yml at deploy time — do not edit in place."
    printf 'window.__RUNTIME_CONFIG__ = %s;\n' "$(jq -c . <<< "$json")"
  } > "$dir/$RUNTIME_CONFIG_FILE.new"
  mv "$dir/$RUNTIME_CONFIG_FILE.new" "$dir/$RUNTIME_CONFIG_FILE"

  # Exactly one manifest entry must now fail, and it must be this file.
  changed=$( (cd "$dir" && sha256sum -c SHA256SUMS 2> /dev/null || true) | grep ': FAILED$' | sed 's/: FAILED$//' || true)
  count=$(printf '%s' "$changed" | grep -c . || true)
  if [ "$count" != "1" ]; then
    echo "::error::Expected exactly 1 file to differ from the manifest after applying runtime configuration, found $count:"
    printf '%s\n' "$changed"
    echo "::error::The deploy step must only ever rewrite $RUNTIME_CONFIG_FILE. Refusing to deploy."
    return 1
  fi
  if [ "$changed" != "./$RUNTIME_CONFIG_FILE" ] && [ "$changed" != "$RUNTIME_CONFIG_FILE" ]; then
    echo "::error::The file that differs from the manifest is '$changed', not $RUNTIME_CONFIG_FILE. Refusing to deploy."
    return 1
  fi
  RUNTIME_CONFIG_SHA=$(sha256sum "$dir/$RUNTIME_CONFIG_FILE" | cut -d' ' -f1)
  echo "Runtime configuration applied: $RUNTIME_CONFIG_FILE only (sha256 $RUNTIME_CONFIG_SHA)."
}
