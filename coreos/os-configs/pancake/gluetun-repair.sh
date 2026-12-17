#!/usr/bin/env bash
###############################################################################
# gluetun-repair.sh — recover a dead PIA endpoint used by Prowlarr
#
# Gluetun's periodic updater runs through an established VPN tunnel. If every
# cached endpoint for the selected region has gone stale, the tunnel never
# comes up and that updater cannot repair it. Autoheal only restarts the same
# broken configuration.
#
# This timer-driven repair is deliberately narrow: it acts only after Gluetun
# has remained unhealthy for two checks and its recent logs show OpenVPN TLS
# negotiation failures. It then runs Gluetun's documented out-of-band server
# updater, recreates Gluetun, verifies the HTTP proxy, and restarts Prowlarr to
# clear its cached proxy health warning. Attempts are rate-limited to six hours.
###############################################################################
set -euo pipefail

STACK_DIR=${STACK_DIR:-/srv/docker/pancake/arr}
STATE_DIR=${STATE_DIR:-/var/lib/gluetun-repair}
FIRST_FAILURE="$STATE_DIR/first-failure"
LAST_ATTEMPT="$STATE_DIR/last-attempt"
MIN_FAILURE_AGE=${MIN_FAILURE_AGE:-300}
COOLDOWN=${COOLDOWN:-21600}

log() { echo "[gluetun-repair] $*"; }

mkdir -p "$STATE_DIR"
exec 9>"$STATE_DIR/lock"
flock -n 9 || exit 0

if [[ ! -f "$STACK_DIR/docker-compose.yml" ]]; then
  log "ERROR: arr stack not found at $STACK_DIR"
  exit 1
fi

health=$(docker inspect gluetun --format '{{if .State.Health}}{{.State.Health.Status}}{{else}}missing{{end}}' 2>/dev/null || echo missing)
if [[ "$health" == healthy ]]; then
  rm -f "$FIRST_FAILURE"
  exit 0
fi

now=$(date +%s)
if [[ ! -f "$FIRST_FAILURE" ]]; then
  printf '%s\n' "$now" > "$FIRST_FAILURE"
  log "Gluetun is $health; waiting for the next check before repair"
  exit 0
fi

first_failure=$(<"$FIRST_FAILURE")
if (( now - first_failure < MIN_FAILURE_AGE )); then
  log "Gluetun is still $health, but has not failed long enough to repair"
  exit 0
fi

# Do not turn authentication, firewall, or provider outages into repeated
# manifest downloads. This repair is specifically for dead cached endpoints.
# grep without -q reads all input, so pipefail still reports a docker failure.
if ! docker logs --since 15m gluetun 2>&1 \
  | grep -E 'TLS key negotiation failed|server IP address .* no longer valid' >/dev/null; then
  log "Gluetun is $health without a stale-endpoint signature; leaving it for alerting"
  exit 0
fi

if [[ -f "$LAST_ATTEMPT" ]]; then
  last_attempt=$(<"$LAST_ATTEMPT")
  if (( now - last_attempt < COOLDOWN )); then
    log "Repair attempted within the last six hours; leaving it for alerting"
    exit 0
  fi
fi
printf '%s\n' "$now" > "$LAST_ATTEMPT"

log "Refreshing the PIA server list"
cd "$STACK_DIR"
docker compose run --rm --no-deps gluetun \
  update -providers "private internet access"

log "Recreating Gluetun with the refreshed server list"
docker compose up -d --force-recreate gluetun

for _ in {1..60}; do
  health=$(docker inspect gluetun --format '{{if .State.Health}}{{.State.Health.Status}}{{else}}missing{{end}}' 2>/dev/null || echo missing)
  [[ "$health" == healthy ]] && break
  sleep 2
done
if [[ "$health" != healthy ]]; then
  log "ERROR: Gluetun is still $health after repair"
  exit 1
fi

if ! docker exec prowlarr curl -fsS --max-time 15 \
  -x http://gluetun:8888 -o /dev/null https://example.com; then
  log "ERROR: Gluetun is healthy but its HTTP proxy test failed"
  exit 1
fi

log "Proxy recovered; restarting Prowlarr to clear cached health failures"
docker compose restart prowlarr
rm -f "$FIRST_FAILURE"
log "Repair complete"
