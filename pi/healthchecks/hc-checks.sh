#!/usr/bin/env bash
# Run every 5 minutes by hc-heartbeat.timer. Reports three checks to
# Healthchecks.io. Each check is a "dead man's switch": Healthchecks.io alerts
# Discord when a check gets a /fail ping, or when its pings stop coming. So if
# the Pi crashes, all three go quiet and alert, even though this runs on the Pi.
#
#   pi-heartbeat  the Pi is up and online
#   qr-site       https://qr.blainweb.com answers 2xx/3xx through Cloudflare
#   pi-runner     the GitHub Actions runner process is running
#
# HC_PING_KEY comes from /etc/default/hc-heartbeat (see hc-heartbeat.service).
set -uo pipefail

SITE_URL="${SITE_URL:-https://qr.blainweb.com}"
HC="https://hc-ping.com/${HC_PING_KEY:?HC_PING_KEY not set}"

# ping <slug> [message]: success ping, or /fail with the message as the body.
ping() {
  local slug=$1 msg=${2:-}
  if [ -z "$msg" ]; then
    curl -fsS --max-time 10 --retry 3 -o /dev/null "$HC/$slug"
  else
    echo "$slug: $msg" >&2
    curl -fsS --max-time 10 --retry 3 -o /dev/null --data-raw "$msg" "$HC/$slug/fail"
  fi
}

rc=0

ping pi-heartbeat || rc=1

# Goes out to Cloudflare and back through the tunnel, so it tests the same
# path visitors use. Retry so one slow response isn't an alert.
code=000
for i in 1 2 3; do
  code=$(curl -s -o /dev/null -w '%{http_code}' -L --max-time 15 "$SITE_URL" || true)
  [[ "$code" =~ ^[23] ]] && break
  [ "$i" -lt 3 ] && sleep 15
done
if [[ "$code" =~ ^[23] ]]; then
  ping qr-site || rc=1
else
  ping qr-site "$SITE_URL returned HTTP $code after 3 tries" || rc=1
fi

# Works however the runner was started (systemd service or run.sh).
if pgrep -f 'Runner.Listener' >/dev/null; then
  ping pi-runner || rc=1
else
  ping pi-runner "GitHub Actions runner process (Runner.Listener) is not running on the Pi" || rc=1
fi

exit "$rc"
