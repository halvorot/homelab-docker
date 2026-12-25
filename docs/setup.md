# Fresh homelab installation

Use this guide on a new Ubuntu Server 24.04 VM with rootful Docker.
For an existing production VM, use [operations](doco-cd.md). A fresh
deployment creates empty application databases. A recovery also needs the
[backed-up data and original keys](doco-cd.md#backups-and-recovery).

## Prepare the VM

1. Create a Proxmox VM on `vmbr0` with a stable DHCP lease, OpenSSH and an
   admin user. Size the data disk for databases, uploads, Docker images and backups.
2. Apply Ubuntu updates and reboot if required. Install
   [Docker Engine and the Compose plugin](https://docs.docker.com/engine/install/ubuntu/)
   and [Tailscale](https://tailscale.com/kb/1031/install-linux) on the host.
   Run `sudo tailscale up`. Verify a second SSH session over Tailscale
   before limiting SSH access on the LAN.
3. Restrict ingress at the Proxmox firewall or router. Docker publishes
   [Beszel](../apps/beszel/compose.yaml) on port 8090. Restrict it to trusted
   clients. [Published ports can bypass UFW](https://docs.docker.com/engine/network/packet-filtering-firewalls/).
4. Review [Better Stack](../apps/betterstack/README.md), the privileged n8n
   sandbox runner and services with Docker socket access. Protect `main`
   with required pull request review and the GitHub-hosted Compose check.
   Anyone who can change the deployment can control this VM.

Run the following blocks separately in Bash on the VM. Stop on any error.
Use a root shell for the rest of the install.

```bash
sudo -i
```

```bash
apt update
apt install -y git ca-certificates openssl
systemctl enable --now docker
docker version
docker compose version
install -d -m 700 /srv/stacks
cd /srv/stacks
git clone --branch main https://github.com/halvorot/homelab-docker.git homelab-docker
cd /srv/stacks/homelab-docker
git log -1 --oneline
docker network inspect homelab-docker >/dev/null 2>&1 || docker network create homelab-docker
```

The public checkout needs no Git token. doco-cd fetches its own copy of
`main`. Keep the controller in its own directory outside the checkout.

## Prepare storage

Mount the data disk before creating directories. Ensure it mounts on boot
before Docker starts. On a restore, recover the original files, ownership,
volumes and keys **before** starting production. Run this block only for new data.

```bash
mkdir -p /srv/data/caddy/{config,data} /srv/data/9router /srv/data/calnode
mkdir -p /srv/data/dawarich/{db,shared,public,storage,watched}
mkdir -p /srv/data/n8n/{postgres,n8n,sandbox-tls} /var/lib/better-stack
chown 1000:1000 /srv/data/n8n/n8n
chown 1000:1000 /srv/data/dawarich/{public,storage,watched}
install -d -m 700 /srv/data/hermes
```

The database images initialize their own directories. See [n8n](../apps/n8n/README.md)
for role creation. Keep the project name `homelab-docker` so named volumes
retain their identity. Caddy, Hermes and 9Router share the internal network
defined in [root Compose](../docker-compose.yml).

## Secrets

1. In [Bitwarden EU](https://vault.bitwarden.eu) → Secrets Manager, open the
   `homelab-docker` project. Give a machine account **Can read** on this project
   only. Generate an access token for the controller. If rebuilding in a new
   organization or project, set the `organizationId:projectId` path in the
   [production manifest](../.doco-cd.production.yml) on `main` before starting.
2. Create one entry per required key below. Use the exact uppercase names
   and raw values without dotenv quotes. Check [the template](../.env.example)
   for examples and optional settings. Use unique keys unless paired.
3. In Cloudflare Zero Trust create a remotely managed tunnel for the domain in
   [Caddyfile](../proxy/Caddyfile). Put its connector token in `CLOUDFLARED_TOKEN`.
   Route the configured hostnames to `http://caddy:80` with the original Host
   header. Configure Access policies for admin sites and keep first-run signups
   private until accounts are claimed.
4. Obtain the external provider credentials for Voiceboard and Better Stack.
   For n8n, use distinct database roles and match the instance sandbox API key
   to an entry in the sandbox API key list. Generate random values in a password
   manager for new installations. Preserve encryption keys on restores.
5. Beszel's agent needs the hub's registration token and public key. On a blank
   hub, set `BESZEL_AGENT_TOKEN` to a temporary random value for startup.
   Finish pairing after the hub starts.

List required key names from the checkout without printing values.

```bash
cd /srv/stacks/homelab-docker
grep -hoE '\$\{[A-Z0-9_]+:\?' docker-compose.yml apps/*/compose.yaml \
  | cut -d: -f1 | cut -c3- | sort -u
```

## Install the controller

Self-updates are enabled on first start. The [production target](../.doco-cd.production.yml)
deploys the apps. The [controller target](../.doco-cd.controller.yml) keeps
[doco-cd itself](../deploy/compose.yaml) up to date. Use the same public HTTPS
clone URL for the controller target and the VM checkout.

Keep controller credentials in a root-only directory outside the Git checkout.

```bash
(
  set -eu
  mkdir -m 700 /srv/stacks/doco-cd
  cd /srv/stacks/doco-cd
  umask 077
  mkdir -m 700 credentials docker
)
cd /srv/stacks/doco-cd
```

If the directory already exists, stop and inspect the existing controller.
Create a [fine-grained GitHub PAT](https://github.com/settings/personal-access-tokens)
limited to `homelab-docker`. Grant **Contents: Read-only** for polling and
**Commit statuses: Read and write** for [deployment results](doco-cd.md#check-a-deployment).
The controller also needs a Bitwarden **machine account access token** to
read [Bitwarden Secrets Manager](https://doco.cd/latest/External-Secrets/Bitwarden-Secrets-Manager/).

```bash
save_token() {
  local token
  read -rsp "$1: " token || return 1
  printf '\n'
  [ -n "$token" ] || return 1
  (umask 077 && printf '%s' "$token" > "credentials/$2" && chmod 600 "credentials/$2")
}
save_token 'Bitwarden machine token' bitwarden
save_token 'GitHub repo token' github
```

For private GHCR packages use a [classic PAT with read:packages](https://docs.github.com/en/packages/working-with-a-github-packages-registry/working-with-the-container-registry#authenticating-to-the-container-registry)
belonging to a user with package read access. Paste it at Docker's password
prompt. Docker writes a dedicated registry config mounted read-only into the
controller. Keep the directory and its backups private.

```bash
read -rp 'GitHub username: ' gh_user
docker --config "$PWD/docker" login ghcr.io -u "$gh_user"
```

## Start production

The first poll can launch all applications. Confirm the intended revision
is on `main`, the Bitwarden keys are ready, and any restored state is in
place. Keep SSH available independently of Cloudflare. Use this block only
on a fresh VM. Stop if a production stack or controller already exists.

```bash
(
  set -euo pipefail
  cd /srv/stacks/doco-cd
  test -s credentials/bitwarden
  test -s credentials/github
  test -s docker/config.json
  chmod 600 docker/config.json
  export DOCKER_CONFIG="$PWD/docker"
  cd /srv/stacks/homelab-docker
  REPO_URL=$(git remote get-url origin)
  export REPO_URL
  test "$REPO_URL" = "$(awk '$1 == "REPO_URL:" {print $2}' .doco-cd.controller.yml)"
  for project in homelab-controller homelab-docker; do
    existing=$(docker ps -aq --filter "label=com.docker.compose.project=$project")
    test -z "$existing" || { echo "$project already exists"; exit 1; }
  done
  for image in $(awk '$1 == "image:" && $2 ~ /^ghcr[.]io\// {print $2}' apps/*/compose.yaml | sort -u); do
    echo "Checking $image"
    docker manifest inspect "$image" >/dev/null
  done
  docker compose --env-file /dev/null -f deploy/compose.yaml config --quiet
  docker compose --env-file /dev/null -f deploy/compose.yaml pull
  docker volume create homelab-controller_data
  docker compose --env-file /dev/null -f deploy/compose.yaml up -d
)
```

[Check both targets](doco-cd.md#check-a-deployment). Expect one healthy
controller and successful `production` and `controller` polls. The app stack
can take up to ten minutes to start. On GitHub, check the deployed commit on
`main` for a successful `doco-cd/production/homelab-docker` status. Confirm
that the next unchanged poll leaves the controller ID stable.

## Finish app setup

- Claim the initial admin accounts before exposing the sites. Confirm the
  tunnel routes in [Caddy](../proxy/Caddyfile) and apply the intended access policies.
- On a fresh Beszel hub, create the admin user and add a local system at
  `/beszel_socket/beszel.sock`. Put the agent token in Bitwarden and compare
  the hub public key with `KEY` in [Beszel Compose](../apps/beszel/compose.yaml).
  Commit the **public** key if it differs. Check the agent connects.
- Complete [Hermes sign-in, messaging and trusted proxy setup](../apps/hermes/README.md#3-register-nous-webapp-sign-in).
  Verify [Better Stack ingestion](../apps/betterstack/README.md#verification-after-deployment).
- Check the n8n editor, run one workflow and verify Dawarich login and history.
  Check a follow-up deployment through a reviewed change to `main`.
  [Set up backups](doco-cd.md#backups-and-recovery) before relying on the VM.
