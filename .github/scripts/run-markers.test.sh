#!/usr/bin/env bash
# Tests for marker_value — the parser the promotion paths use to read a
# build label and a package digest out of artifact *names*, without
# downloading anything.
set -euo pipefail
cd "$(dirname "$0")/../.." || exit 1
source .github/scripts/test-lib.sh
source .github/scripts/run-markers.sh

NAMES=$(printf '%s\n' \
  'webapp-abc123' \
  'webapp-abc123.label.ms-2026.07.42' \
  'webapp-abc123.sha256.0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef' \
  'webapp-abc123.sbom.spdx.json')

check "finds the label marker" \
  "$(marker_value "$NAMES" 'webapp-abc123.label.')" "ms-2026.07.42"

check "finds the digest marker" \
  "$(marker_value "$NAMES" 'webapp-abc123.sha256.')" \
  "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"

check "returns empty for an absent prefix" \
  "$(marker_value "$NAMES" 'webapp-abc123.image.' || true)" ""

note "signals failure for an absent prefix" \
  "$(marker_value "$NAMES" 'webapp-abc123.image.' > /dev/null 2>&1 && echo no || echo yes)"

# A marker with nothing after the prefix carries no value — treating it as
# present would let an empty label or digest through to a deploy.
EMPTY=$(printf '%s\n' 'webapp-abc123.label.')
note "treats a value-less marker as absent" \
  "$(marker_value "$EMPTY" 'webapp-abc123.label.' > /dev/null 2>&1 && echo no || echo yes)"

# The digest prefix must not accidentally match the label marker (both start
# with the artifact name).
check "does not confuse one marker prefix for another" \
  "$(marker_value "$NAMES" 'webapp-abc123.s' || true)" "ha256.0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"

# Artifact names can legitimately contain dots; the value is everything after
# the prefix, not up to the next dot.
check "keeps dots inside the marker value" \
  "$(marker_value "$(printf '%s\n' 'x.label.a.b.c')" 'x.label.')" "a.b.c"

finish
