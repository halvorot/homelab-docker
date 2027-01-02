# Operate doco-cd

Use [fresh installation](setup.md) for an empty VM. Run these commands on the
homelab VM as root. The controller polls two targets on `main` every two
minutes. It manages itself as `homelab-controller` and the applications as
`homelab-docker`. The VM stores credentials in `/srv/stacks/doco-cd` and
a recovery checkout in `/srv/stacks/homelab-docker`.

| Change | Where to make it | How it takes effect |
| --- | --- | --- |
| App image, settings, route or tracked mount | Reviewed PR to `main` | doco-cd polls Git every two minutes |
| Application secret | Edit the existing key in Bitwarden EU | The next poll compares resolved values and redeploys affected services |
| Controller image or settings | Review [controller Compose](../deploy/compose.yaml) in Git | The [controller poll](../.doco-cd.controller.yml) checks the replacement's health and hands over |
| Machine token or registry login | Protected VM files in the controller directory | Recreate the controller from the current Git config after rotation |

## Check a deployment

On GitHub, open **Commits** on `main` and click the status icon beside the
merged commit. doco-cd reports deployment progress and results under
`doco-cd/production/homelab-docker` or `doco-cd/controller/homelab-controller`.
These statuses appear after merge when a deployment is needed. Use the logs
below to verify polling or investigate a missing status.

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
final job result. Run the block again after an update to get the new ID.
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

## Reload versioned configuration

Keep source-controlled configuration in repository-relative read-only bind
mounts (or Compose file-backed configs) and persistent application data in
named volumes or absolute host paths. By default, doco-cd recreates only the
services using a changed config, secret or bind mount; unchanged services keep
their existing revision. Do not enable stack-wide `force_recreate` for this.

Caddy is an exception because it can reload configuration without stopping
the proxy. The pinned doco-cd version supports
[ignored recreation and signals](https://github.com/kimdre/doco-cd/blob/v0.146.0/wiki/docs/Deploy-Settings.md#prevent-recreation-on-config-secret-or-bind-mount-changes):
`cd.doco.deployment.recreate.ignore` matches only the container target
`/etc/caddy/Caddyfile`. doco-cd keeps a
[live copy](https://github.com/kimdre/doco-cd/blob/v0.146.0/wiki/docs/Reference/Artifact-Storage.md#live-files)
of that file, updates it in place and sends `SIGUSR1` to Caddy when its
content changes. Caddy 2.11+ supports this signal when started with a config
file; keep Git as the sole configuration source, since out-of-band admin API
changes can disable signal-driven reloads.
See [Caddy run and reload](https://caddyserver.com/docs/command-line#caddy-run).

- A Caddyfile-only commit should reload the existing container, preserving
  connections as supported by Caddy. Adding/removing the live mount or
  changing the service/image still recreates Caddy normally. Expect a brief
  proxy interruption on the first rollout of this setup.
- For other application configs (e.g. SearXNG settings or Hermes managed
  files), keep normal doco-cd recreation unless the service demonstrably
  supports safe in-place reload. If it does, opt in for the precise container
  path and the documented signal, and test reload before adding the labels.
  Do not ignore environment/content-backed secrets or configs: their values
  only update when the container is recreated.
- Database initialization scripts only run when the entrypoint initializes
  a new data directory; recreating the service is not a substitute for a
  database migration.

For Caddyfile changes, use `caddy validate --config proxy/Caddyfile --adapter caddyfile`
with the deployed Caddy version if you want to check the proposal locally.
After merging, check the production deployment and run:

```bash
docker inspect --format '{{.Id}} {{.State.Health.Status}}' caddy
docker logs --since=10m caddy
```

Confirm the expected routes through Cloudflare, including Dawarich login and
redirects. On a subsequent Caddyfile-only change, confirm that the container
ID is unchanged, the reload succeeded in the Caddy logs, and the new route
behavior is visible. A successful controller signal alone does not prove that
Caddy accepted the file. If the reload fails, Caddy keeps the previous active
configuration; revert via Git and check the next deployment, or explicitly
recreate only Caddy from the reviewed configuration if needed.

## Rotate credentials

For an application token, issue a new value, update Bitwarden and check the
next production poll. Verify the affected app before revoking the old token.
Coordinate paired values. PostgreSQL passwords for existing roles must also
change in the database. Follow each app's rekey procedure for encryption keys.

For the controller, work in `/srv/stacks/doco-cd`. Use the
[hidden prompts](setup.md#install-the-controller) to replace only the affected
file. Root owns `credentials/bitwarden`, `credentials/github` and
`docker/config.json` with mode 600. All three files are mounted read-only
by absolute path. A registry login can replace its file on disk.
Verify the new login and refresh the mounts
using the reviewed production file in the separate VM checkout:

```bash
(
  set -eu
  cd /srv/stacks/homelab-docker
  test "$(git branch --show-current)" = main
  test -z "$(git status --porcelain)"
  git pull --ff-only origin main
  export DOCKER_CONFIG=/srv/stacks/doco-cd/docker
  REPO_URL=$(git remote get-url origin)
  export REPO_URL
  docker compose --env-file /dev/null -f deploy/compose.yaml config --quiet
  docker compose --env-file /dev/null -f deploy/compose.yaml up -d --force-recreate doco-cd
)
```

Keep a recovery copy of the credentials in secure storage. Verify the next
poll before revoking the original token.

## Upgrade the controller

1. Review Renovate's tag and multi-platform digest in [deploy/compose.yaml](../deploy/compose.yaml).
   Check release notes and take a backup. Keep `homelab-controller`, service
   `doco-cd`, external `homelab-controller_data` and the credential paths stable.
2. Wait for CI and merge the PR. On its next poll, doco-cd starts a replacement
   alongside the running controller when possible. The replacement must pass
   its health check before it takes over. Leave host ports and `container_name`
   unset so both containers can briefly run together.
3. [Check the running image](#check-a-deployment), health and both targets.
   If the update fails, check the logs and merge a fix or revert. doco-cd
   needs a new commit to retry.

Verify Bitwarden, polling and GHCR separately. See [doco-cd self-updates](https://doco.cd/latest/Advanced/Self-Updating/)
for health checks and failure handling.

## Pause and roll back

Use [the status commands](#check-a-deployment) in the same shell first.
Wait until one healthy controller remains after an update, then run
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
  test "$(git branch --show-current)" = main
  test -z "$(git status --porcelain)"
  git pull --ff-only origin main
  export DOCKER_CONFIG=/srv/stacks/doco-cd/docker
  REPO_URL=$(git remote get-url origin)
  export REPO_URL
  docker volume inspect homelab-controller_data >/dev/null
  docker compose --env-file /dev/null -f deploy/compose.yaml up -d doco-cd
)
```

Verify app health and data. Keep the controller volume with its update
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
