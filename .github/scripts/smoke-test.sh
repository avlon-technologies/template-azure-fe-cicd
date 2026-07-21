#!/usr/bin/env bash
# Post-deploy verification — the check that turns "the deploy command
# returned 0" into "the intended build is actually serving".
#
# Two assertions, both required:
#   1. The site answers at all: GET / returns 2xx and looks like the SPA
#      shell (an App Service that is up but serving the default placeholder
#      page would otherwise pass).
#   2. The RIGHT build is serving: GET /build-info.js reports the exact label
#      this deploy intended. This is what catches a swap that silently didn't
#      take effect, a wrong-artifact deploy, or a cached shell.
#
# Retries absorb cold starts and slot warm-up (App Service can take tens of
# seconds after a swap), and a label mismatch counts as "not ready yet" until
# the loop times out — so a slow rollout is not reported as a wrong build.
#
# Usage: smoke-test.sh <base-url> <expected-label> [description]
#
# Tests: .github/scripts/smoke-test.test.sh (run on every PR by the
# "Test workflow scripts" job in on-pr.yml).
set -uo pipefail

URL="${1:?usage: smoke-test.sh <base-url> <expected-label> [description]}"
EXPECTED="${2:?expected build label is required}"
WHAT="${3:-deployment}"

ATTEMPTS="${SMOKE_ATTEMPTS:-15}"
DELAY="${SMOKE_DELAY:-10}"
TIMEOUT="${SMOKE_TIMEOUT:-30}"

# Pulls "label" out of the build-info.js assignment. Deliberately a line-wise
# match on the generated shape (JSON.stringify with indent 2) rather than a
# JS parse — the smoke test must not execute bytes fetched from a server it
# is in the middle of validating.
extract_label() {
  sed -n 's/.*"label"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -1
}

DEPLOYED=""
for i in $(seq 1 "$ATTEMPTS"); do
  SHELL_BODY=$(curl -fsS --max-time "$TIMEOUT" "$URL/" || true)
  if printf '%s' "$SHELL_BODY" | grep -q 'id="root"'; then
    INFO=$(curl -fsS --max-time "$TIMEOUT" "$URL/build-info.js" || true)
    DEPLOYED=$(printf '%s' "$INFO" | extract_label)
    if [ "$DEPLOYED" = "$EXPECTED" ]; then
      echo "Healthy: $URL is serving build $DEPLOYED"
      exit 0
    fi
    echo "Attempt $i: site answering but reports build '${DEPLOYED:-<none>}', want '$EXPECTED'"
  else
    echo "Attempt $i: $WHAT not ready yet"
  fi
  [ "$i" -lt "$ATTEMPTS" ] && sleep "$DELAY"
done

echo "::error::Smoke test failed for $WHAT at $URL (last build seen: '${DEPLOYED:-<none>}', expected '$EXPECTED')."
exit 1
