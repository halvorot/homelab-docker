# Move the homelab to doco-cd

Run host commands on the Ubuntu VM over Tailscale SSH. The first production
deployment needs a maintenance window. The probe can run alongside the runner.

## 1. Preserve the current deployment

- Keep the runner, `PLATFORM_ENV` and `GHCR_PAT` available for rollback.
  GitHub hides saved secret values. Use your original production dotenv or
  a verified private copy from the last successful runner checkout. Back it up
  outside the runner workspace with mode 600 before another checkout.
- Record the last successful deployment SHA. Back up the databases, /srv/data,
  /var/lib/better-stack and Docker named volumes. Check the current mounts
  for local files missing from Git. In particular, compare Homepage's config
  and images with the tracked files. Save any runtime-only files you need
  before the runner checkout is replaced. Relative mounts
  switch to doco-cd's revision directory. Keep persistent state outside it.
- Verify the existing project label is `homelab-docker` and record volume names.
  Stop here if the project differs. A different project can create empty volumes.

```bash
docker inspect caddy --format '{{index .Config.Labels "com.docker.compose.project"}}'
docker volume ls --filter label=com.docker.compose.project=homelab-docker
docker network inspect homelab-docker --format '{{.Name}}'
docker ps -a --filter label=com.docker.compose.project=homelab-docker --format '{{.Names}}'
```

## 2. Populate Bitwarden Secrets Manager

1. Select your region when registering. For EU use https://vault.bitwarden.eu.
   Create or open the organization and the `homelab-docker` project.
2. Create one secret per required production variable, preserving the exact
   uppercase key and effective value. Remove dotenv quoting and escapes as
   appropriate. Keep all existing passwords, keys and paired tokens intact.
   Dawarich settings live in [Compose](../apps/dawarich/compose.yaml).
   Store only `DAWARICH_POSTGRES_PASSWORD` and `DAWARICH_SECRET_KEY_BASE`
   for Dawarich in Bitwarden.
   Keep unrelated backup credentials and Hermes' own /srv/data/hermes/.env
   separate. Use unique keys. Add a temporary `DOCO_PROBE` with value `one`.
3. Create a machine account named `doco-cd`. Give it **Can read** only on
   this project. Generate an access token and save it privately for step 4.
4. Both [probe](../.doco-cd.probe.yml) and [production](../.doco-cd.production.yml)
   use the same Bitwarden EU project. The project path contains only public identifiers.

In a trusted checkout with the production dotenv, list consumed key names only.
Compare them with Bitwarden before cutover. Compose defaults cover optional
variables. Check any values that differ from those defaults.

```bash
./scripts/deploy.sh config --quiet
./scripts/deploy.sh config --variables | awk -F '[=[:space:]]+' '$1 ~ /^[A-Z][A-Z0-9_]*$/ && $1 != "NAME" {print $1}' | sort -u
```

The runner checkout may contain a stale dotenv. Verify credentials against
the current production source. Never paste a production dotenv into chat or CI logs.

## 3. Merge and prepare GitHub

Review the migration, run PR validation and merge to main. This makes the
old deploy workflow manual-only. Wait for any in-flight runner job to finish.
Require passing validation before merging future changes. Polling follows
main directly, independently of the post-merge Actions run.

Create a [fine-grained GitHub PAT](https://github.com/settings/personal-access-tokens/new?name=doco-cd%20homelab-docker&contents=read&expires_in=90).
Choose the repository owner, **Only select repositories** → `homelab-docker`
and **Contents → Read-only**. Schedule renewal before expiry.
For private GHCR packages use a classic PAT with read:packages
and package read access. Use a separate pull credential from the fallback
runner so you can revoke the old one later.

## 4. Install the controller on the VM

Run these commands in Bash as root on the VM. Keep the controller separate
from the self-hosted runner and the managed stack. The controller has Docker
socket access, so restrict write access to main.

### Check the VM and clone main

Start from a fresh /srv/stacks directory. Paste the HTTPS clone URL from
GitHub → Code when prompted. Enter your GitHub username at Git's prompt
and the **fine-grained PAT** at the password prompt. Keep credentials out of
the URL. Run each block separately and stop on any error.

```bash
docker compose version
docker network inspect homelab-docker --format '{{.Name}}'
mkdir -p /srv/stacks
cd /srv/stacks
```

```bash
read -rp 'Repository HTTPS clone URL: ' repo_url
git -c credential.helper= clone --branch main "$repo_url" homelab-docker
```

Check the three deployment files are on main before starting. If you cloned
before the merge, update that checkout with `git -c credential.helper= pull --ff-only origin main`.

```bash
cd /srv/stacks/homelab-docker
git ls-files --error-unmatch deploy/compose.yaml .doco-cd.probe.yml .doco-cd.production.yml
```

### Prepare the controller

The following first-install commands create a separate controller directory
with a two-minute poll targeting only the probe. The controller defaults to
Bitwarden EU. The checkout's application dotenv is separate.

```bash
cd /srv/stacks/homelab-docker
repo_url=$(git remote get-url origin)
install -d -m 700 /srv/stacks/doco-cd
install -m 600 deploy/compose.yaml /srv/stacks/doco-cd/compose.yaml
cd /srv/stacks/doco-cd
umask 077
mkdir -p credentials docker
printf 'REPO_URL=%s\nPOLL_TARGET=probe\n' "$repo_url" > .env
```

### Save credentials

Keep the controller's startup credentials on the VM under `/srv/stacks/doco-cd`.
The controller needs them before it can fetch application secrets from Bitwarden.

| Credential | File relative to the controller directory |
| --- | --- |
| Fine-grained GitHub PAT (Contents read) | `credentials/github` |
| Bitwarden machine account token (project read) | `credentials/bitwarden` |
| Classic GitHub PAT (read:packages) | `docker/config.json`, created by Docker login |

Run this block in the controller directory. At the hidden prompts paste the
Bitwarden machine token followed by the same fine-grained GitHub PAT used
for cloning. The function keeps both tokens out of shell history.

```bash
save_token() {
  local token
  read -rsp "$1: " token || return 1
  printf '\n'
  [ -n "$token" ] || return 1
  printf '%s' "$token" > "$2" && chmod 600 "$2"
}
save_token 'Bitwarden machine token' credentials/bitwarden &&
  save_token 'GitHub Contents read PAT' credentials/github
```

At Docker's password prompt paste the **classic GHCR PAT** with read:packages.

```bash
read -rp 'GitHub username: ' gh_user
docker --config "$PWD/docker" login ghcr.io -u "$gh_user"
```

Verify the registry login can pull your images before the maintenance window.
This reads the image names from the checkout and checks registry manifests
without starting any services. If a pull fails, check the package's access
settings and token scope.

```bash
chmod 600 docker/config.json
test -s credentials/github && test -s credentials/bitwarden && test -s docker/config.json
(
  set -eu
  for image in $(awk '$1 == "image:" && $2 ~ /^ghcr.io\// {print $2}' /srv/stacks/homelab-docker/apps/*/compose.yaml); do
    echo "Checking $image"
    docker --config "$PWD/docker" manifest inspect "$image" >/dev/null
  done
)
```

### Start the probe

Confirm Bitwarden has `DOCO_PROBE=one` and the machine account can read
the project. Check the controller starts successfully.

```bash
cd /srv/stacks/doco-cd
docker compose config --quiet && docker compose up -d
docker compose logs --tail=60 doco-cd
```

The three bootstrap credentials stay on the VM. After changing them, recreate
the controller with `docker compose up -d --force-recreate` from this directory.

## 5. Prove rotation before downtime

Check the probe after one poll. Change only DOCO_PROBE in Bitwarden to
`two`. Wait up to two minutes plus deployment time and repeat the commands.
Expect a new container ID and the new marker on the same Git commit.
Inspect only this disposable marker. Resolve any errors before continuing.

```bash
probe=$(docker ps -q --filter label=com.docker.compose.project=homelab-probe)
docker inspect --format '{{.Id}}' "$probe"
docker exec "$probe" printenv PROBE
```

## 6. Cut over

Confirm no pending changes to main. Keep SSH open through Tailscale.
Stop polling and remove the disposable probe first.

```bash
cd /srv/stacks/doco-cd
docker compose down
DOCO_PROBE=cleanup docker compose -p homelab-probe -f /srv/stacks/homelab-docker/deploy/probe.yaml down
```

Remove DOCO_PROBE from Bitwarden. Inspect the current application file list
and working directory from the runner. Verify every file still exists and
the list matches the successful deployment. Save the file list for rollback.
The existing containers need recreation under doco-cd ownership. The following
`down` keeps named volumes and the external network. Never add `-v` or prune.

```bash
old_files=$(docker inspect caddy --format '{{index .Config.Labels "com.docker.compose.project.config_files"}}')
old_dir=$(docker inspect caddy --format '{{index .Config.Labels "com.docker.compose.project.working_dir"}}')
printf '%s\n' "$old_dir" "$old_files"
```

Use the protected production dotenv from step 1. Replace its path below.
Check the service list before running the shutdown command.

```bash
export COMPOSE_FILE="$old_files" COMPOSE_PATH_SEPARATOR=,
docker compose --project-directory "$old_dir" --env-file /path/to/production.env -p homelab-docker config --services
docker compose --project-directory "$old_dir" --env-file /path/to/production.env -p homelab-docker down --timeout 60
unset COMPOSE_FILE COMPOSE_PATH_SEPARATOR
```

After successful shutdown, enable production.

```bash
cd /srv/stacks/doco-cd
sed -i 's/^POLL_TARGET=probe$/POLL_TARGET=production/' .env
docker compose up -d --force-recreate
docker compose logs -f --tail=80 doco-cd
```

## 7. Verify and retire the runner

```bash
docker ps -a --filter label=com.docker.compose.project=homelab-docker --format 'table {{.Names}}\t{{.Status}}'
docker inspect caddy hermes homepage --format '{{.Name}} {{range .Mounts}}{{.Source}} -> {{.Destination}} {{end}}'
```

Check Caddy routes, Cloudflare Tunnel, Homepage, Hermes managed config,
n8n workflows, Dawarich history, and existing named volume contents.
Check any exited initialization jobs for a zero exit code. Check the next
poll skips an unchanged deployment. Verify a Git change through a reviewed PR.

Once satisfied, retire the manual deploy workflow and dedicated runner,
remove the old runner workspace dotenv, delete the GitHub production secrets
and revoke the old package token after checking for other consumers.
The controller copy in /srv/stacks/doco-cd is managed separately. To upgrade,
review and copy the updated deploy/compose.yaml there and run `docker compose up -d`.

## Rollback

Stop the controller first. If it created production containers, use the
same project-scoped shutdown procedure with the current Compose paths and
matching dotenv. Keep the controller data volume for its bind mounts.
Restore the last good values and run the manual deploy workflow on the
migration branch with the working application configuration. Verify services
and data before resuming traffic. Restore backups if an app migrated its data
incompatibly. Keep one deployer active at a time.

## Later rotations

Edit a project secret in place. Every two minutes doco-cd checks Git and
Bitwarden. Compose recreates services whose resolved configuration changed.
Coordinate paired credential changes with the issuer and consumers.
For existing PostgreSQL databases, change the role password in PostgreSQL
as part of the rotation. Preserve encryption keys until the app's rekey
procedure is complete. Updating an initial password may only affect new installs.

[Bitwarden provider](https://doco.cd/latest/External-Secrets/Bitwarden-Secrets-Manager/) ·
[Polling](https://doco.cd/latest/Poll-Settings/) ·
[Bind mounts](https://doco.cd/latest/Reference/Artifact-Storage/) ·
[Registry authentication](https://doco.cd/latest/Advanced/Container-Registry-Authentication/)
