#!/bin/sh
set -eu

project_dir=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
port=$((20000 + ($$ % 20000)))
log_file=$(mktemp)
body_file=$(mktemp)
header_file=$(mktemp)
runtime_dir=$(mktemp -d)
server_pid=

cleanup() {
  if [ -n "$server_pid" ]; then
    kill "$server_pid" 2>/dev/null || true
    wait "$server_pid" 2>/dev/null || true
  fi
  rmdir "$runtime_dir" 2>/dev/null || true
}
trap cleanup EXIT INT TERM

cd "$runtime_dir"
HOST=127.0.0.1 PORT="$port" "$project_dir/bin/dual-write-gap-lab" >"$log_file" 2>&1 &
server_pid=$!
base_url="http://127.0.0.1:$port"

attempt=0
while [ "$attempt" -lt 120 ]; do
  if curl -fsS "$base_url/healthz" >/dev/null 2>&1; then
    break
  fi
  if ! kill -0 "$server_pid" 2>/dev/null; then
    cat "$log_file"
    exit 1
  fi
  attempt=$((attempt + 1))
  sleep 0.05
done

test "$(curl -fsS "$base_url/healthz")" = "ok"
grep -q "\"url\":\"$base_url\"" "$log_file"
curl -fsS "$base_url/" >"$body_file"
grep -q "The row committed" "$body_file"
grep -q "HANDOFF WORKBENCH" "$body_file"
curl -fsS "$base_url/styles.css" | grep -q -- "--orange"
curl -fsS "$base_url/app.js" | grep -q "renderChart"

curl -fsS "$base_url/api/simulate" >"$body_file"
jq -e '.strategies | length == 4' "$body_file" >/dev/null
jq -e '.strategies[0].metrics.missing_events > 0' "$body_file" >/dev/null
jq -e '.strategies[1].metrics.phantom_events > 0' "$body_file" >/dev/null
jq -e '.strategies[2].metrics.duplicate_effects > 0' "$body_file" >/dev/null
jq -e '.strategies[3].recommended == true' "$body_file" >/dev/null
jq -e '.strategies[3].metrics.event_fidelity_percent == 100' "$body_file" >/dev/null

curl -fsS \
  "$base_url/api/simulate?orders_per_second=-1&minutes=999&database_failure_percent=999&publish_failure_percent=-5&relay_batch_size=999999&relay_interval_seconds=0&consumer_dedupe_minutes=999999&publish_retries=-4&alert_age_seconds=0" \
  >"$body_file"
jq -e '.config.orders_per_second == 1' "$body_file" >/dev/null
jq -e '.config.minutes == 60' "$body_file" >/dev/null
jq -e '.config.database_failure_percent == 30' "$body_file" >/dev/null
jq -e '.config.publish_failure_percent == 0' "$body_file" >/dev/null
jq -e '.config.relay_batch_size == 5000' "$body_file" >/dev/null
jq -e '.config.relay_interval_seconds == 1' "$body_file" >/dev/null
jq -e '.config.consumer_dedupe_minutes == 1440' "$body_file" >/dev/null
jq -e '.config.publish_retries == 0' "$body_file" >/dev/null
jq -e '.config.alert_age_seconds == 1' "$body_file" >/dev/null

curl -fsS \
  "$base_url/api/simulate?database_failure_percent=NaN&publish_failure_percent=Infinity&acknowledgement_loss_percent=-Infinity" \
  >"$body_file"
jq -e '.config.database_failure_percent == 2' "$body_file" >/dev/null
jq -e '.config.publish_failure_percent == 5' "$body_file" >/dev/null
jq -e '.config.acknowledgement_loss_percent == 3' "$body_file" >/dev/null

status=$(curl -sS -o "$body_file" -w '%{http_code}' "$base_url/missing")
test "$status" = "404"
jq -e '.error == "not found"' "$body_file" >/dev/null

status=$(curl -sS -X POST -o "$body_file" -w '%{http_code}' "$base_url/api/simulate")
test "$status" = "405"
jq -e '.error == "method not allowed"' "$body_file" >/dev/null

curl -fsS -D "$header_file" -o /dev/null "$base_url/"
grep -qi '^content-security-policy:' "$header_file"
grep -qi '^referrer-policy: no-referrer' "$header_file"
grep -qi '^x-content-type-options: nosniff' "$header_file"
grep -qi '^x-frame-options: DENY' "$header_file"

if HOST=example.com PORT="$port" "$project_dir/bin/dual-write-gap-lab" >"$body_file" 2>&1; then
  echo "invalid HOST unexpectedly succeeded" >&2
  exit 1
fi
grep -q "HOST must be" "$body_file"

printf '%s\n' "ServerTest: relocated runtime, routes, semantics, clamps, non-finite input, assets, methods, headers, and environment passed"
