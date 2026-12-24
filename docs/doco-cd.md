# Operate doco-cd

Use [fresh installation](setup.md) for an empty VM. Run these commands on the
homelab VM as root. The installed controller lives at `/srv/stacks/doco-cd`.
It manages the separate `homelab-docker` Compose project from `main`.

| Change | Where to make it | How it takes effect |
| --- | --- | --- |
| App image, settings, route or tracked mount | Reviewed PR to `main` | doco-cd polls Git every two minutes |
| Application secret | Edit the existing key in Bitwarden EU | The next poll compares resolved values and redeploys affected services |
| Controller image or settings | Review [controller Compose](../deploy/compose.yaml) in Git and update the installed copy | Recreate the controller on the VM |
| Machine token or registry login | Protected files under the controller directory | Recreate the controller after replacing the credential |

## Check a deployment

```bash
cd /srv/stacks/doco-cd
docker compose ps
docker compose logs --since=15m --tail=60 doco-cd
docker ps -a --filter label=com.docker.compose.project=homelab-docker \
  --format 'table {{.Names}}\t{{.Status}}'
```

Check `target=production`, the merged revision and the final job result.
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

Controller settings are copied at install. Updating `deploy/compose.yaml` in Git
does not upgrade the running controller. A change to an app image tag in an
app's Compose file does deploy through Git.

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
Use the dedicated Docker config directory for GHCR. Verify the new login,
then run `docker compose up -d --force-recreate` and check the next poll.
Keep a separate recovery copy of the bootstrap credentials in secure storage.

## Upgrade the controller

Review the new version and controller diff. Preserve the installed project
name, volume, secrets and production target. The following assumes the separate
checkout is clean and tracks `main`. A brief controller restart pauses polling
while existing apps keep running.

```bash
cd /srv/stacks/homelab-docker
git pull --ff-only origin main
cd /srv/stacks/doco-cd
diff -u compose.yaml ../homelab-docker/deploy/compose.yaml
```

A diff exits 1 when files differ. Review it before applying this block.

```bash
(
  set -eu
  cd /srv/stacks/doco-cd
  backup=$(mktemp ./compose.previous.XXXXXXXX)
  cp -p compose.yaml "$backup"
  printf 'Previous controller: %s\n' "$backup"
  install -m 600 ../homelab-docker/deploy/compose.yaml compose.yaml
  docker compose config --quiet
  docker compose config | grep -F 'target: production' >/dev/null
  docker compose pull
  docker compose up -d
  docker compose logs --tail=30 doco-cd
)
```

To roll back the controller, restore the saved file to `compose.yaml` and
run `docker compose up -d` from this directory. Keep the controller data volume
and its credentials. The controller can self-update only after a separate
[managed takeover](https://doco.cd/latest/Advanced/Self-Updating/).

## Pause and roll back

To stop automatic changes during an incident, use `docker compose stop doco-cd`
from `/srv/stacks/doco-cd`. Existing application containers keep running.

- **Git** — revert the offending change through a PR. Verify the fix is on
  `main` before restarting polling. Check for incompatible database migrations
  before deploying an older image.
- **Bitwarden** — restore the known-good value together with the issuing
  service or database. A Git revert cannot reverse a Bitwarden edit.
- **Controller** — restore the previous Compose file or credentials as above.

Resume with `docker compose up -d` in the controller directory. Check the
deployment and app data. Avoid a second deployer, volume pruning or removing
the controller's data volume. The running stack can depend on its bind mounts.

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

## Retire the private runner

Run once after the migration. Keep the runner stopped and idle until cleanup
is complete. Verify a successful production poll, a Bitwarden-only update
and a Git deployment. Confirm no other repositories or jobs need this runner.

1. After merging the cleanup, check the deployed site and the next production
   poll. Expect `healthy` with an empty label. Confirm no deployments are queued.

   ```bash
   docker inspect winelottery --format '{{.State.Health.Status}} {{index .Config.Labels "homelab.deploy-test"}}'
   ```

2. Check that no container still mounts the old workspace. Inspect stopped
   containers too. If a path is printed or Docker reports an error, resolve
   that before deleting files. Adjust the path for a nonstandard installation.

   ```bash
   (
     set -eo pipefail
     docker ps -aq | xargs -r docker inspect --type container \
       --format '{{range .Mounts}}{{println $.Name .Source}}{{end}}' \
       | awk 'index($0, "/actions-runner/") {print}'
   )
   systemctl list-unit-files 'actions.runner.*'
   ```

3. In the dedicated runner's installation directory, check `sudo ./svc.sh status`.
   If installed as a service, stop it if running and use `sudo ./svc.sh uninstall`.
   In the repo's **Settings → Actions → Runners**, select that runner and choose
   **Remove**. Run GitHub's temporary removal command as the original runner
   user in its install directory. Verify it disappears from the runner list
   and systemd. [GitHub removal guide](https://docs.github.com/en/actions/how-tos/manage-runners/self-hosted-runners/remove-runners)
4. Review repository and `production` environment secrets. Retire `PLATFORM_ENV`
   and the runner's `GHCR_PAT` after verifying the backup and that nothing
   else uses them. Revoke any unused clone PAT and the old registry token only
   if distinct from the VM's live package credential. Keep the VM's registry
   login and Bitwarden machine token. CI uses GitHub's job token.
5. Remove the retired runner's private workspace, cached checkout credentials
   and dedicated service account after checking for other uses. Delete any remaining
   `DOCO_PROBE` in Bitwarden once the probe is gone. Keep the probe files in
   Git for future installs. Preserve `/srv/stacks/doco-cd`, the independent
   checkout, live mounts, the external network and Docker volumes.
