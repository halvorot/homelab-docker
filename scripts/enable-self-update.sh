#!/usr/bin/env bash
# One-time takeover of the existing production controller, on the VM only.
set -euo pipefail

fail() {
  echo "$*" >&2
  exit 1
}

case "${1:-}" in
  --check|--apply) ;;
  *) fail "Usage: $0 --check | --apply" ;;
esac

repo=/srv/stacks/homelab-docker
controller=/srv/stacks/doco-cd
project=homelab-controller
service=doco-cd
volume=homelab-controller_data

[[ $EUID == 0 && $(docker context show) == default && -z ${DOCKER_HOST:-} ]] ||
  fail "Run as root on the VM using the local default Docker context."
cd "$repo"
branch=$(git branch --show-current)
changes=$(git status --porcelain)
[[ $branch == main && -z $changes ]] ||
  fail "Use a clean main checkout."
sha=$(git rev-parse HEAD)
remote_sha=$(git ls-remote --exit-code origin refs/heads/main | cut -f1)
[[ $sha == "$remote_sha" ]] ||
  fail "Update the checkout to the current origin/main first."

cd "$controller"
for file in compose.yaml .env credentials/bitwarden docker/config.json; do
  [[ -s $file ]] || fail "Missing or empty: $file"
done
for file in {docker-compose,compose}.override.{yaml,yml}; do
  [[ ! -e $file ]] || fail "Check the local override: $file"
done
grep -qx 'POLL_TARGET=production' .env || fail "Expected the existing production controller."
repo_url=$(awk '$1 == "REPO_URL:" {print $2}' "$repo/.doco-cd.controller.yml")
if grep '^BITWARDEN_URL=' .env | grep -vxF 'BITWARDEN_URL=https://vault.bitwarden.eu' >/dev/null ||
   grep -q '^COMPOSE_PROJECT_NAME=' .env; then
  fail "Review host overrides before the controller takes over."
fi
grep -Fxq "REPO_URL=$repo_url" .env ||
  fail "Check the public repository URL against .doco-cd.controller.yml."

# Match the running instance before any recreation. Never create a replacement volume.
id=$(docker ps --no-trunc -q --filter "label=com.docker.compose.project=$project" \
  --filter "label=com.docker.compose.service=$service")
[[ -n $id && $id != *$'\n'* ]] || fail "Expected exactly one running controller."
local_id=$(docker compose -f compose.yaml ps -q "$service")
[[ -n $local_id && $id == "$local_id"* ]] ||
  fail "The local Compose file does not own the running controller."
mount=$(docker inspect --format '{{range .Mounts}}{{if eq .Destination "/data"}}{{.Name}}{{end}}{{end}}' "$id")
[[ $mount == "$volume" ]] || fail "Unexpected /data volume: $mount"
docker volume inspect "$volume" >/dev/null
# Check the active poll and provider without printing container environment values.
running_config=$(docker inspect --format '{{range .Config.Env}}{{println .}}{{end}}' "$id" |
  grep -E '^(SELF_UPDATE_ENABLED=|SECRET_PROVIDER_API_URL=|POLL_CONFIG=| +target: | +.*url: )')
grep -Fq 'target: production' <<<"$running_config" || fail "Live instance is not polling production."
grep -Fq "url: $repo_url" <<<"$running_config" || fail "Live repository URL differs."
grep -Fq 'https://vault.bitwarden.eu/api' <<<"$running_config" || fail "Check the live Bitwarden region."
if grep -ixq 'SELF_UPDATE_ENABLED=true' <<<"$running_config"; then
  fail "Self-update already enabled. Check the controller logs before proceeding."
fi
unset running_config
unset REPO_URL BITWARDEN_URL COMPOSE_PROJECT_NAME

candidate="$repo/deploy/compose.yaml"
compose=(docker compose --env-file "$controller/.env" -f "$candidate")
"${compose[@]}" config --quiet
image=$("${compose[@]}" config --images)
[[ $image =~ ^ghcr[.]io/[^/]+/doco-cd:[0-9.]+@sha256:[a-f0-9]{64}$ ]] || fail "Expected a single pinned controller image."
printf 'Verified %s/%s, volume %s, main %s\nController image: %s\n' "$project" "$service" "$volume" "$sha" "$image"
if [[ $1 == --check ]]; then
  exit 0
fi

# Pull before touching the installed file. Keep the original next to its relative mounts.
docker --config "$controller/docker" pull "$image"
[[ $(git -C "$repo" rev-parse HEAD) == "$sha" && $(docker compose -f compose.yaml ps -q "$service") == "$local_id" ]] ||
  fail "The checkout or controller changed during the image pull. Check again."
backup=$(mktemp ./compose.before-self-update.XXXXXXXX)
cp compose.yaml "$backup"
printf 'Saved controller config: %s/%s\n' "$controller" "$backup"
install -m 600 "$candidate" compose.yaml
docker compose -f compose.yaml up -d --force-recreate --pull never --no-deps "$service"
