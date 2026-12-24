# Operate doco-cd

Use [fresh installation](setup.md) for an empty VM. Run these commands on the
homelab VM as root. On an existing manual install, [enable self-updates once](self-update.md).
The controller polls two separate Compose projects on `main` every two minutes.
It owns `homelab-controller` and deploys apps to `homelab-docker`. Bootstrap files
and credentials stay under `/srv/stacks/doco-cd`.

| Change | Where to make it | How it takes effect |
| --- | --- | --- |
| App image, settings, route or tracked mount | Reviewed PR to `main` | doco-cd polls Git every two minutes |
| Application secret | Edit the existing key in Bitwarden EU | The next poll compares resolved values and redeploys affected services |
| Controller image or settings | Review [controller Compose](../deploy/compose.yaml) in Git | The [controller poll](../.doco-cd.controller.yml) checks the replacement's health and hands over |
| Machine token or registry login | Protected VM files in the controller directory | Recreate the controller from the current Git config after rotation |

## Check a deployment

```bash
controller_id() {
  docker ps -q --filter label=com.docker.compose.project=homelab-controller \
    --filter label=com.docker.compose.service=doco-cd
}
id=$(controller_id)
docker inspect --format '{{.Config.Image}} {{.State.Health.Status}}' "$id"
docker logs --since=15m --tail=60 "$id"
docker ps -a --filter label=com.docker.compose.project=homelab-docker \
  --format 'table {{.Names}}\t{{.Status}}'
```

Check the target (`production` or `controller`), the merged revision and the
final job result. Run the block again after a handover to get the new ID.
A successful poll with no changes should leave container IDs stable.
The n8n sandbox certificate job exits with code zero. The Beszel agent
can take two minutes for its first health check. Verify web routes, login
and existing data in the affected apps. Redact sensitive output before sharing.

For a private image pull failure, check the exact image and tag using
`docker --config /srv/stacks/doco-cd/docker manifest inspect IMAGE >/dev/null`.
For interpolation failures compare key names with [the variable list](setup.md#secrets)
and check project read access. A release can take up to the production manifest's
ten-minute timeout. Check the failing service's health and logs before restarting it.

## Change an app

1. Open a PR. Update [the production manifest](../.doco-cd.production.yml)
   when adding or removing a Compose file. Keep the root file first.
2. Review image tags, host mounts, required secrets, shared networks, data
   migrations and Caddy routes. Add any new Bitwarden keys **before** merging.
   Use `${KEY:?Set KEY}` for required credentials, and add the name to
   [the key template](../.env.example) with a non-secret example.
3. Wait for GitHub-hosted validation. Merge and check the next poll.
   The VM watches `main` directly. A push to a feature branch alone leaves
   production running the current revision.
4. When retiring a service, remove its routes and dependencies. Production
   keeps orphans by design. Review the retired container's labels and mounts,
   then stop and remove only that container after preserving any needed data.
   Keep its volumes through the rollback window.

## Rotate credentials

For an application token, create the replacement at the issuer first, update
Bitwarden, verify the consumer and then revoke the old credential. Coordinate
paired values. Existing PostgreSQL roles need a database password update.
Initialization variables act on first boot. Follow the app's rekey process for
encryption keys. Use [the probe](setup.md#verify-the-probe) on new installs
to test automatic updates without rotating a production key.

For the controller, work in `/srv/stacks/doco-cd`. Use the
[hidden prompts](setup.md#install-the-controller) to replace only the affected
file. Root owns `credentials/bitwarden` and `docker/config.json` with mode 600.
The two host files are mounted read-only by absolute path. A registry login
can replace its file on disk. Verify the new login and refresh the mounts
using the reviewed production file in the separate VM checkout:

```bash
(
  set -eu
  cd /srv/stacks/homelab-docker
  git pull --ff-only origin main
  cd /srv/stacks/doco-cd
  docker compose --env-file .env -f ../homelab-docker/deploy/compose.yaml config --quiet
  docker compose --env-file .env -f ../homelab-docker/deploy/compose.yaml up -d --force-recreate doco-cd
)
```

Keep a recovery copy of the credentials in secure storage. Verify the next
poll before revoking the original token.

## Upgrade the controller

1. Review Renovate's tag and multi-platform digest in [deploy/compose.yaml](../deploy/compose.yaml).
   Check release notes and take a backup. Keep `homelab-controller`, service
   `doco-cd`, external `homelab-controller_data` and the credential paths stable.
2. Merge to `main` after CI passes. The existing controller checks the
   `controller` target on the next poll. The default self-update strategy starts
   the new version alongside the old instance where possible. The health check
   gates the handover. A fixed container name or host port prevents this strategy.
3. [Check the active image](#check-a-deployment), health and both targets on
   the next poll. No host pull, SSH deployment or cron job is needed. The
   controller manifest keeps previous images for recovery. A failed release
   needs a new commit to retry. Revert or fix the bad commit on `main`.

The manual copy in `/srv/stacks/doco-cd` can become stale after the first
upgrade. Use labels to identify the running service. The controller's health
check verifies its process. Verify Bitwarden, polling and GHCR separately.
See [upstream handover and failure handling](https://doco.cd/latest/Advanced/Self-Updating/).

## Pause and roll back

Use [the status commands](#check-a-deployment) in the same shell first.
Wait for any active handover to settle to one controller, then run
`docker stop "$(controller_id)"` to pause polling. Existing apps keep running.

- **Git** — revert the change through a PR. Check for incompatible database
  migrations before deploying an older image.
- **Bitwarden** — restore the known-good value together with the issuing
  system. A Git revert cannot reverse a Bitwarden edit.
- **Controller** — if the old controller is healthy, merge a revert and let
  it poll again. For a broken controller, first fix `main`, then use the
  recovery commands below.

To resume a manually stopped controller, run `docker start "$id"` with the
exact stopped ID from the status check. For recovery where the controller
cannot start, verify no second instance or update helper is running and use
the reviewed fixed revision:

```bash
(
  set -eu
  cd /srv/stacks/homelab-docker
  git pull --ff-only origin main
  cd /srv/stacks/doco-cd
  docker volume inspect homelab-controller_data >/dev/null
  docker compose --env-file .env -f ../homelab-docker/deploy/compose.yaml up -d doco-cd
)
```

Verify app health and data. Keep the controller volume, including its update
journal and app bind mounts. Never run a second production controller or prune
volumes during recovery.

## Backups and recovery

Keep an encrypted backup off the VM and test a restore in isolation. Record
the deployed SHA and image versions. Back up before database upgrades.

- Include all VM data disks, `/srv/data`, `/var/lib/better-stack` and Docker
  named volumes. Include Beszel and Dockhand state and the controller's data.
  Take consistent PostgreSQL dumps for n8n and Dawarich or quiesce writes
  before a disk backup. Preserve ownership and the n8n encryption material.
- Back up `/srv/stacks/doco-cd` securely. Preserve the matching Bitwarden
  secrets, Hermes credentials and local app settings. Git stores the desired
  application config. Runtime writes inside a [revision directory](https://doco.cd/latest/Reference/Artifact-Storage/)
  can disappear on the next deployment.
- For a full VM restore, isolate the restored host before boot. Stop its
  controller and tunnel before allowing outbound access. Verify mounts,
  databases, keys and volumes. Run only one production controller and tunnel
  during switchover. For a new VM with restored app data, follow
  [setup](setup.md#prepare-storage) and restore state before production.
