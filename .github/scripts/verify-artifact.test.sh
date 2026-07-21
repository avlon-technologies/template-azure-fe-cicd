#!/usr/bin/env bash
# Tests for verify-artifact.sh — the integrity checks that stand in for
# container-image digest pinning on this template's App Service target.
#
# These are the controls between a tampered artifact and production, so the
# suite covers the rejection paths at least as thoroughly as the happy ones.
set -uo pipefail
cd "$(dirname "$0")/../.." || exit 1
source .github/scripts/test-lib.sh
source .github/scripts/verify-artifact.sh

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

# Builds a pristine "site" directory with a manifest, exactly as _build.yml
# produces it.
make_site() { # <dir>
  local d="$1"
  mkdir -p "$d/assets"
  printf '<div id="root"></div>\n' > "$d/index.html"
  printf 'window.__RUNTIME_CONFIG__ = { "PUBLIC_ENVIRONMENT_NAME": "local" };\n' > "$d/runtime-config.js"
  printf 'window.__BUILD_INFO__ = { "label": "ms-demo.3" };\n' > "$d/build-info.js"
  printf 'console.log(1)\n' > "$d/assets/app.js"
  (cd "$d" && find . -type f ! -name SHA256SUMS -print0 | sort -z | xargs -0 sha256sum > SHA256SUMS)
}

make_metadata() { # <file> <label> <commit> <branch>
  jq -n --arg l "$2" --arg c "$3" --arg b "$4" \
    '{schemaVersion: 1, label: $l, commit: $c, branch: $b}' > "$1"
}

## verify_package_digest ------------------------------------------------------
printf 'package bytes\n' > "$WORK/pkg.tar.gz"
GOOD=$(sha256sum "$WORK/pkg.tar.gz" | cut -d' ' -f1)

verify_package_digest "$WORK/pkg.tar.gz" "$GOOD" > /dev/null 2>&1
check "digest: matching package accepted" "$?" "0"

verify_package_digest "$WORK/pkg.tar.gz" "$(printf '0%.0s' {1..64})" > /dev/null 2>&1
note "digest: mismatched digest rejected" "$([ "$?" != 0 ] && echo yes || echo no)"

verify_package_digest "$WORK/missing.tar.gz" "$GOOD" > /dev/null 2>&1
note "digest: missing package rejected" "$([ "$?" != 0 ] && echo yes || echo no)"

# A short/garbage digest must be refused rather than compared — otherwise a
# caller that resolved an empty marker would deploy whatever it downloaded.
verify_package_digest "$WORK/pkg.tar.gz" "" > /dev/null 2>&1
note "digest: empty expected digest rejected" "$([ "$?" != 0 ] && echo yes || echo no)"
verify_package_digest "$WORK/pkg.tar.gz" "abc123" > /dev/null 2>&1
note "digest: malformed expected digest rejected" "$([ "$?" != 0 ] && echo yes || echo no)"

## verify_manifest ------------------------------------------------------------
SITE="$WORK/site"
make_site "$SITE"

verify_manifest "$SITE" > /dev/null 2>&1
check "manifest: pristine site verifies" "$?" "0"

printf 'tampered\n' >> "$SITE/assets/app.js"
verify_manifest "$SITE" > /dev/null 2>&1
note "manifest: tampered file rejected" "$([ "$?" != 0 ] && echo yes || echo no)"

rm -rf "$SITE"
make_site "$SITE"
rm "$SITE/SHA256SUMS"
verify_manifest "$SITE" > /dev/null 2>&1
note "manifest: missing SHA256SUMS rejected" "$([ "$?" != 0 ] && echo yes || echo no)"

## validate_metadata ----------------------------------------------------------
META="$WORK/metadata.json"
make_metadata "$META" "ms-demo.3" "shaA" "milestone/demo"

validate_metadata "$META" "ms-demo.3" "shaA" > /dev/null 2>&1
check "metadata: agreeing metadata accepted" "$?" "0"

validate_metadata "$META" "ms-demo.3" "shaA" "milestone/" > /dev/null 2>&1
check "metadata: milestone branch accepted when required" "$?" "0"

validate_metadata "$META" "ms-other.9" "shaA" > /dev/null 2>&1
note "metadata: label disagreement rejected" "$([ "$?" != 0 ] && echo yes || echo no)"

validate_metadata "$META" "ms-demo.3" "shaB" > /dev/null 2>&1
note "metadata: commit disagreement rejected" "$([ "$?" != 0 ] && echo yes || echo no)"

make_metadata "$META" "ms-demo.3" "shaA" "feature/sneaky"
validate_metadata "$META" "ms-demo.3" "shaA" "milestone/" > /dev/null 2>&1
note "metadata: non-milestone origin rejected when required" "$([ "$?" != 0 ] && echo yes || echo no)"

validate_metadata "$WORK/absent.json" "ms-demo.3" "shaA" > /dev/null 2>&1
note "metadata: missing file rejected" "$([ "$?" != 0 ] && echo yes || echo no)"

printf 'not json\n' > "$WORK/bad.json"
validate_metadata "$WORK/bad.json" "ms-demo.3" "shaA" > /dev/null 2>&1
note "metadata: malformed JSON rejected" "$([ "$?" != 0 ] && echo yes || echo no)"

jq -n '{schemaVersion: 99, label: "ms-demo.3", commit: "shaA", branch: "milestone/demo"}' > "$WORK/v99.json"
validate_metadata "$WORK/v99.json" "ms-demo.3" "shaA" > /dev/null 2>&1
note "metadata: unknown schema version rejected" "$([ "$?" != 0 ] && echo yes || echo no)"

## apply_runtime_config -------------------------------------------------------
rm -rf "$SITE"
make_site "$SITE"

apply_runtime_config "$SITE" '{"PUBLIC_ENVIRONMENT_NAME":"prod","PUBLIC_API_BASE_URL":"https://api.example.com"}' > /dev/null 2>&1
check "runtime config: applied successfully" "$?" "0"

note "runtime config: file now carries the environment's values" \
  "$(grep -q 'api.example.com' "$SITE/runtime-config.js" && echo yes || echo no)"

note "runtime config: assigns the global the app reads" \
  "$(grep -q '__RUNTIME_CONFIG__' "$SITE/runtime-config.js" && echo yes || echo no)"

# Everything except runtime-config.js must still match the manifest — this is
# the assertion that keeps "build once, deploy many" honest.
FAILED=$( (cd "$SITE" && sha256sum -c SHA256SUMS 2>/dev/null || true) | grep -c ': FAILED$')
check "runtime config: exactly one file differs from the manifest" "$FAILED" "1"
note "runtime config: index.html is untouched" \
  "$( (cd "$SITE" && sha256sum -c SHA256SUMS 2>/dev/null || true) | grep -q '^\./index.html: OK' && echo yes || echo no)"

apply_runtime_config "$SITE" '' > /dev/null 2>&1
note "runtime config: empty configuration rejected" "$([ "$?" != 0 ] && echo yes || echo no)"

apply_runtime_config "$SITE" 'not json' > /dev/null 2>&1
note "runtime config: non-JSON rejected" "$([ "$?" != 0 ] && echo yes || echo no)"

apply_runtime_config "$SITE" '["an","array"]' > /dev/null 2>&1
note "runtime config: JSON that is not an object rejected" "$([ "$?" != 0 ] && echo yes || echo no)"

rm -rf "$SITE"
make_site "$SITE"
rm "$SITE/runtime-config.js"
apply_runtime_config "$SITE" '{"PUBLIC_ENVIRONMENT_NAME":"prod"}' > /dev/null 2>&1
note "runtime config: artifact without a config seam rejected" "$([ "$?" != 0 ] && echo yes || echo no)"

# Tamper with a second file first: the single-file assertion must catch it
# rather than shipping quietly.
rm -rf "$SITE"
make_site "$SITE"
printf 'injected\n' >> "$SITE/index.html"
apply_runtime_config "$SITE" '{"PUBLIC_ENVIRONMENT_NAME":"prod"}' > /dev/null 2>&1
note "runtime config: a second modified file is caught" "$([ "$?" != 0 ] && echo yes || echo no)"

# Values must be rendered as data, never concatenated into executable JS.
rm -rf "$SITE"
make_site "$SITE"
apply_runtime_config "$SITE" '{"PUBLIC_API_BASE_URL":"https://x/\";alert(1);//"}' > /dev/null 2>&1
note "runtime config: injection attempt stays inside a JSON string" \
  "$(grep -q ';alert(1);' "$SITE/runtime-config.js" && grep -q '\\"' "$SITE/runtime-config.js" && echo yes || echo no)"

finish
