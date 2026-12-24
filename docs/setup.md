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
   organization or project, update `organizationId:projectId` in both
   [probe](../.doco-cd.probe.yml) and [production](../.doco-cd.production.yml)
   on `main` before proceeding. Use distinct keys within this dedicated project.
2. Add the temporary `DOCO_PROBE` key with value `one`. Create one entry per
   required key below, using raw values without dotenv quoting. The
   [template](../.env.example) lists the names and examples. Compose defaults
   cover optional settings. Keep passwords and keys unique unless paired.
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

Run once on a fresh VM. The controller has its own Compose project
`homelab-controller`, named data volume and root-only configuration directory.
The initial install uses a local Compose override to poll **only the probe**.
Production follows [the controller target](../.doco-cd.controller.yml) in Git.
Keep the public Git URL in that target identical to this checkout's origin.
The controller reads application secrets from Bitwarden at deployment time.

```bash
(
  set -eu
  cd /srv/stacks/homelab-docker
  repo_url=$(git remote get-url origin)
  mkdir -m 700 /srv/stacks/doco-cd
  install -m 600 deploy/compose.yaml /srv/stacks/doco-cd/compose.yaml
  install -m 600 deploy/probe.override.yaml /srv/stacks/doco-cd/compose.override.yaml
  cd /srv/stacks/doco-cd
  umask 077
  mkdir -m 700 credentials docker
  printf 'REPO_URL=%s\n' "$repo_url" > .env
)
cd /srv/stacks/doco-cd
```

If the directory already exists, stop and inspect the existing controller.
Enter the Bitwarden **machine account access token** at the hidden prompt.
Store only the token in the file. The controller needs it before it can
read [Bitwarden Secrets Manager](https://doco.cd/latest/External-Secrets/Bitwarden-Secrets-Manager/).

```bash
save_bitwarden_token() {
  local token
  read -rsp 'Bitwarden machine token: ' token || return 1
  printf '\n'
  [ -n "$token" ] || return 1
  printf '%s' "$token" > credentials/bitwarden && chmod 600 credentials/bitwarden
}
save_bitwarden_token
```

For private GHCR packages use a [classic PAT with read:packages](https://docs.github.com/en/packages/working-with-a-github-packages-registry/working-with-the-container-registry#authenticating-to-the-container-registry)
belonging to a user with package read access. Paste it at Docker's password
prompt. Docker writes a dedicated registry config mounted read-only into the
controller. Keep the directory and its backups private.

```bash
read -rp 'GitHub username: ' gh_user
docker --config "$PWD/docker" login ghcr.io -u "$gh_user"
```

Check the credentials and image permissions before production. The probe
itself only uses a public Alpine image.

```bash
(
  set -eu
  cd /srv/stacks/doco-cd
  test -s credentials/bitwarden && test -s docker/config.json || exit 1
  chmod 600 docker/config.json
  for image in $(awk '$1 == "image:" && $2 ~ /^ghcr\.io\// {print $2}' /srv/stacks/homelab-docker/apps/*/compose.yaml | sort -u); do
    echo "Checking $image"
    docker --config "$PWD/docker" manifest inspect "$image" >/dev/null
  done
  if docker volume inspect homelab-controller_data >/dev/null 2>&1; then
    echo 'Controller data already exists. Check the backup or running installation.'
    exit 1
  fi
  docker volume create homelab-controller_data
  test -f compose.override.yaml
  docker compose config --quiet
  docker compose config | grep -F 'target: probe' >/dev/null
  docker compose up -d
  docker compose logs --tail=30 doco-cd
)
```

## Verify the probe

Wait up to two minutes plus startup time. Run this block, change only
`DOCO_PROBE` from `one` to `two` in Bitwarden, wait for the next poll and
run it again. Expect a new ID and the value `two` on the same Git revision.
If it fails, [check the logs](doco-cd.md#check-a-deployment) before switching.

```bash
probe=$(docker ps -q --filter label=com.docker.compose.project=homelab-probe)
docker inspect --format '{{.Id}}' "$probe"
docker exec "$probe" printenv PROBE
```

## Enable production

The controller reuses the external `homelab-controller_data` volume created
above. Moving the probe override out of Compose discovery enables both the
application and controller polls. Use this one-time handover for a new host.
For a running production controller, follow [takeover](self-update.md).

Check that `main` contains the intended version and all production secrets
are populated. Only run this on a fresh or restored VM with no existing
production containers. Keep SSH available independently of the tunnel.

```bash
(
  set -eu
  cd /srv/stacks/doco-cd
  test -f compose.override.yaml
  docker compose config | grep -F 'target: probe' >/dev/null
  existing=$(docker ps -aq --filter label=com.docker.compose.project=homelab-docker)
  test -z "$existing" || { echo "Production already exists"; exit 1; }
  docker compose stop doco-cd
  DOCO_PROBE=cleanup docker compose -p homelab-probe \
    -f /srv/stacks/homelab-docker/deploy/probe.yaml down
  docker compose -f compose.yaml config --quiet
  docker compose -f compose.yaml config | grep -F 'target: production' >/dev/null
  docker compose -f compose.yaml config | grep -F 'target: controller' >/dev/null
  mv compose.override.yaml probe.disabled.yaml
  docker compose up -d --force-recreate
  docker compose logs --tail=30 doco-cd
)
```

Remove the temporary `DOCO_PROBE` key from Bitwarden after removing the
probe. After takeover the installed Compose copy is for recovery only.
[Verify deployment and the next poll](doco-cd.md#check-a-deployment).
Allow up to ten minutes for the initial stack to start.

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
