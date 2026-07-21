#!/usr/bin/env bash
# Tests for smoke-test.sh against a real local HTTP server.
#
# The smoke test is the pipeline's strongest single guarantee — "green" means
# the RIGHT build is serving, not merely that something answered — so the
# suite exercises it end to end over HTTP rather than by stubbing curl.
set -uo pipefail
cd "$(dirname "$0")/../.." || exit 1
source .github/scripts/test-lib.sh

WORK=$(mktemp -d)
SERVER_PID=""
cleanup() {
  [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2> /dev/null
  rm -rf "$WORK"
}
trap cleanup EXIT

DOCROOT="$WORK/www"
mkdir -p "$DOCROOT"

write_site() { # <label>
  printf '<!doctype html><html><body><div id="root"></div></body></html>\n' > "$DOCROOT/index.html"
  printf 'window.__BUILD_INFO__ = {\n  "label": "%s",\n  "commit": "abc"\n};\n' "$1" > "$DOCROOT/build-info.js"
}

write_site "ms-demo.3"

# Bind an ephemeral port so parallel runs (and a developer's own dev server)
# cannot collide. -u is required: the "Serving HTTP on ... port N" banner this
# loop parses is buffered otherwise. --bind pins IPv4, since the default is
# IPv6-only on some hosts and the curl calls below use 127.0.0.1.
"$PY" -u -m http.server 0 --bind 127.0.0.1 --directory "$DOCROOT" > "$WORK/server.log" 2>&1 &
SERVER_PID=$!
URL=""
for _ in $(seq 1 50); do
  PORT=$(sed -n 's/.*port \([0-9]*\).*/\1/p' "$WORK/server.log" | head -1)
  if [ -n "$PORT" ] && curl -fsS --max-time 2 "http://127.0.0.1:$PORT/" > /dev/null 2>&1; then
    URL="http://127.0.0.1:$PORT"
    break
  fi
  sleep 0.2
done
if [ -z "$URL" ]; then
  echo "FATAL: could not start the fixture HTTP server."
  cat "$WORK/server.log"
  exit 1
fi

# Fast failure loops: these tests are about the decision logic, not patience.
export SMOKE_ATTEMPTS=2 SMOKE_DELAY=1 SMOKE_TIMEOUT=5

.github/scripts/smoke-test.sh "$URL" "ms-demo.3" > /dev/null 2>&1
check "passes when the site serves the expected build" "$?" "0"

# The failure this assertion exists for: the site is perfectly healthy, but it
# is serving the PREVIOUS build — a swap that didn't take effect, or a deploy
# that shipped the wrong artifact.
.github/scripts/smoke-test.sh "$URL" "ms-demo.4" > /dev/null 2>&1
note "fails when a different build is serving" "$([ "$?" != 0 ] && echo yes || echo no)"

# An App Service that is up but serving the platform's default page answers
# 200 without the SPA shell — that must not count as healthy.
printf '<html><body>Your web app is running</body></html>\n' > "$DOCROOT/index.html"
.github/scripts/smoke-test.sh "$URL" "ms-demo.3" > /dev/null 2>&1
note "fails on a placeholder page that is not the app" "$([ "$?" != 0 ] && echo yes || echo no)"

write_site "ms-demo.3"
rm "$DOCROOT/build-info.js"
.github/scripts/smoke-test.sh "$URL" "ms-demo.3" > /dev/null 2>&1
note "fails when build-info.js is absent" "$([ "$?" != 0 ] && echo yes || echo no)"

write_site "ms-demo.3"
.github/scripts/smoke-test.sh "http://127.0.0.1:1/" "ms-demo.3" > /dev/null 2>&1
note "fails when nothing is listening" "$([ "$?" != 0 ] && echo yes || echo no)"

# The label is matched exactly: a prefix must not satisfy it, or rolling from
# ms-demo.3 to ms-demo.30 could report green on the wrong build.
write_site "ms-demo.30"
.github/scripts/smoke-test.sh "$URL" "ms-demo.3" > /dev/null 2>&1
note "does not accept a label that merely starts with the expected one" \
  "$([ "$?" != 0 ] && echo yes || echo no)"

# Diagnostics matter: the operator must see what was actually serving.
write_site "ms-other.9"
OUT=$(.github/scripts/smoke-test.sh "$URL" "ms-demo.3" 2>&1 || true)
note "reports the build it actually saw" \
  "$(printf '%s' "$OUT" | grep -q 'ms-other.9' && echo yes || echo no)"

finish
