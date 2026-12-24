# Enable controller self-updates on an existing VM

Follow this once for the manually installed **production** controller.
Use [fresh setup](setup.md) for a new machine. The [upstream takeover guide](https://doco.cd/latest/Advanced/Self-Updating/#migrating-an-existing-instance)
requires the running project's identity, service and data to match the deployment in Git.

| Docker resource | Required value |
| --- | --- |
| Controller project / service | `homelab-controller` / `doco-cd` |
| Existing Docker volume at `/data` | `homelab-controller_data` (external) |
| Read-only files on the host | `/srv/stacks/doco-cd/credentials/bitwarden` and `/srv/stacks/doco-cd/docker/config.json` |
| Git targets | `production` for apps, `controller` for doco-cd, both on `main` |

The [controller target](../.doco-cd.controller.yml) supplies the public HTTPS
URL when doco-cd evaluates [its Compose file](../deploy/compose.yaml) in its
own checkout. Credential paths are absolute because the checkout changes with
each revision. No additional Bitwarden project, clone PAT or second permanent
controller is required. The existing controller only polls production, so
merging the initial PR alone cannot turn on the second poll.

## 1. Prepare

- Merge the self-update PR after validation passes. Keep further controller
  updates out of `main` until this handover is verified.
- Use root over SSH on the VM. Confirm production is healthy, no jobs are in
  flight and the controller volume and credentials are backed up securely.
  Keep the old image available. The controller pauses briefly during the
  one-time recreation. The application stack stays up.
- The public checkout at `/srv/stacks/homelab-docker` should be clean and
  tracking `main`. Do not run `apply-self --bootstrap` on an existing VM.

```bash
cd /srv/stacks/homelab-docker
git status -sb
git pull --ff-only origin main
git --no-pager log -1 --oneline
./scripts/enable-self-update.sh --check
```

The [preflight](../scripts/enable-self-update.sh) checks the production target,
repository, running Docker labels, named volume, credential files and rendered
controller config. If anything differs, stop and resolve it. Do not create a
new volume or rename the controller to get past a failed check.

## 2. Hand over once

```bash
cd /srv/stacks/homelab-docker
./scripts/enable-self-update.sh --apply
```

The command repeats the checks, pulls the pinned image, prints the backup
path, installs the new Compose file and recreates only `doco-cd`. Save that
path. The existing controller dotenv stays untouched. Its previous `POLL_TARGET`
setting is no longer used by the Git-managed controller.

## 3. Verify

Run after startup and again after two polling intervals. During handover
two controller containers can briefly coexist. Expect one healthy container
once settled, the original volume, and successful polls for both targets.

```bash
docker ps --filter label=com.docker.compose.project=homelab-controller \
  --filter label=com.docker.compose.service=doco-cd \
  --format 'table {{.ID}}\t{{.Image}}\t{{.Status}}'
id=$(docker ps -q --filter label=com.docker.compose.project=homelab-controller \
  --filter label=com.docker.compose.service=doco-cd)
docker inspect --format '{{range .Mounts}}{{if eq .Destination "/data"}}{{.Name}}{{end}}{{end}}' "$id"
docker logs --since=10m --tail=80 "$id"
```

Check the controller job for the merged revision. An unchanged service may
be kept in place. Confirm the next unchanged polls leave the ID stable.
For the first reviewed Renovate PR, compare the [running image and health](doco-cd.md#check-a-deployment)
before and after merging. The controller ID should change when its image does.

## If takeover fails

Check logs first. If a replacement is in progress, allow the health timeout
and handover to finish. Do not start a second controller. If the manual recreation
failed and you need the old production-only controller, restore the **exact**
file printed by the installer. Keep the original dotenv, credentials and volume.
Only run the following after checking there is no active handover.

```bash
(
  set -eu
  cd /srv/stacks/doco-cd
  read -rp 'Saved compose.before-self-update file path: ' previous
  test -s "$previous"
  docker compose -f "$previous" --env-file .env config --quiet
  docker compose -f "$previous" --env-file .env config | grep -F 'target: production' >/dev/null
  install -m 600 "$previous" compose.yaml
  docker compose -f compose.yaml up -d --force-recreate --pull never doco-cd
)
```

After successful takeover, [operate the managed controller](doco-cd.md#upgrade-the-controller)
through Git. Keep the VM copy for recovery. Routine `docker compose up` with
an old local copy could put an older controller back in charge.
