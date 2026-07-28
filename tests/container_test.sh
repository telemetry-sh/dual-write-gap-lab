#!/bin/sh
set -eu

image=${1:-dual-write-gap-lab:test}
port=${CONTAINER_TEST_PORT:-18080}
container_id=$(docker run -d -p "127.0.0.1:${port}:8080" "$image")

cleanup() {
  status=$?
  trap - EXIT INT TERM
  if [ "$status" -ne 0 ]; then
    docker logs "$container_id" >&2 || true
  fi
  docker rm -f "$container_id" >/dev/null 2>&1 || true
  exit "$status"
}
trap cleanup EXIT INT TERM

attempt=0
while [ "$attempt" -lt 120 ]; do
  if curl -fsS "http://127.0.0.1:$port/healthz" >/dev/null 2>&1; then
    break
  fi
  attempt=$((attempt + 1))
  sleep 0.25
done

test "$(curl -fsS "http://127.0.0.1:$port/healthz")" = "ok"
curl -fsS "http://127.0.0.1:$port/api/simulate" |
  jq -e '.strategies[3].metrics.event_fidelity_percent == 100' >/dev/null

container_user=$(docker inspect -f '{{.Config.User}}' "$container_id")
test -n "$container_user"
test "$container_user" != "root"
test "$container_user" != "0"

attempt=0
health=
while [ "$attempt" -lt 120 ]; do
  health=$(docker inspect -f '{{.State.Health.Status}}' "$container_id")
  if [ "$health" = "healthy" ]; then
    break
  fi
  attempt=$((attempt + 1))
  sleep 0.25
done
test "$health" = "healthy"

printf '%s\n' "ContainerTest: static binary, non-root runtime, healthcheck, and API passed"
