#!/usr/bin/env bash
set -euo pipefail

image=$1
signal=$2
shift 2

# Validate only the proposed configuration, never mount production state.
docker run --rm --network none \
  --mount "type=bind,source=$PWD/proxy/Caddyfile,target=/etc/caddy/Caddyfile,readonly" \
  "$image" caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile

# Exercise the service command and the configured signal without publishing ports
# or connecting to any homelab networks. Overwrite the mounted file in place,
# just as doco-cd does with its live copy.
tmp=$(mktemp -d)
id=
cleanup() {
  local rc=$?
  if [[ -n "$id" ]]; then
    if (( rc != 0 )); then
      docker logs "$id" >&2 || true
    fi
    docker rm -f "$id" >/dev/null || true
  fi
  rm -rf -- "$tmp"
}
trap cleanup EXIT

write_config() {
  printf 'http://127.0.0.1:8080 {\n\trespond "%s"\n}\n' "$1" > "$tmp/Caddyfile"
}

wait_for_response() {
  local expected=$1
  local response
  for _ in {1..40}; do
    if response=$(docker exec "$id" wget -q -T 2 -O - http://127.0.0.1:8080 2>/dev/null) &&
      [[ "$response" == "$expected" ]]; then
      return
    fi
    sleep 0.25
  done
  echo "Caddy did not serve the expected response: $expected" >&2
  return 1
}

write_config before
id=$(docker run -d --network none \
  --mount "type=bind,source=$tmp/Caddyfile,target=/etc/caddy/Caddyfile,readonly" \
  "$image" "$@")
wait_for_response before

write_config after
docker kill --signal "$signal" "$id" >/dev/null
wait_for_response after
echo "Caddy reload passed using $signal (same container)."
