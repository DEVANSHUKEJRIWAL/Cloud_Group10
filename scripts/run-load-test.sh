#!/usr/bin/env bash
# Phase 4 stress test: runs scripts/enpm818n-load-test.jmx in non-GUI mode and builds
# JMeter's HTML report.
#
# Usage:
#   bash scripts/run-load-test.sh <host> [protocol] [threads] [duration_seconds]
#
# Examples (from the repo root, after terraform apply):
#   bash scripts/run-load-test.sh "$(terraform -chdir=terraform output -raw alb_dns_name)"
#   bash scripts/run-load-test.sh enpm818n-shop.click https 150 900
#
# Optional env vars: RAMPUP (default 120 s), THINK_MS (default 200), OUT_DIR.
set -euo pipefail

HOST="${1:?usage: $0 <host> [protocol] [threads] [duration_seconds]}"
PROTOCOL="${2:-http}"
THREADS="${3:-100}"
DURATION="${4:-900}"
RAMPUP="${RAMPUP:-120}"
THINK_MS="${THINK_MS:-200}"

# Accept a full URL too (e.g. the site_url output): keep just the host name.
HOST="${HOST#http://}"
HOST="${HOST#https://}"
HOST="${HOST%%/*}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OUT_DIR="${OUT_DIR:-$HOME/enpm818n-loadtest/$(date +%Y%m%d-%H%M%S)}"

if ! command -v jmeter >/dev/null 2>&1; then
  echo "jmeter not found. Install it first (macOS: brew install jmeter, or https://jmeter.apache.org/download_jmeter.cgi)" >&2
  exit 1
fi

mkdir -p "$OUT_DIR"

echo "=== Load test: $THREADS users, ${RAMPUP}s ramp-up, ${DURATION}s total against $PROTOCOL://$HOST ==="
echo "=== Results go to $OUT_DIR ==="

jmeter -n \
  -t "$SCRIPT_DIR/enpm818n-load-test.jmx" \
  -Jhost="$HOST" \
  -Jprotocol="$PROTOCOL" \
  -Jthreads="$THREADS" \
  -Jrampup="$RAMPUP" \
  -Jduration="$DURATION" \
  -Jthink_ms="$THINK_MS" \
  -l "$OUT_DIR/results.jtl" \
  -j "$OUT_DIR/jmeter.log" \
  -e -o "$OUT_DIR/report"

echo "=== Done. HTML report: $OUT_DIR/report/index.html ==="
