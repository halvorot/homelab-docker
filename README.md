# homelab-docker

A single Ubuntu VM runs the homelab. Every two minutes, doco-cd checks
`main` and Bitwarden Secrets Manager EU. It applies changes through the local
Docker socket. GitHub-hosted Actions validate pull requests and pushes to
`main`. Deployment can start before post-merge checks finish.

Self-updates are enabled from the first start. Merge a reviewed Renovate
PR to upgrade doco-cd. It checks the replacement's health before switching.

- [Set up a fresh VM](docs/setup.md) from an empty disk or a backup.
- [Operate doco-cd](docs/doco-cd.md) to check a deployment, rotate secrets,
  upgrade the controller or roll back.
- [Back up and restore the homelab](docs/doco-cd.md#backups-and-recovery).

## What lives where

| Location | Purpose |
| --- | --- |
| [Production manifest](.doco-cd.production.yml) | Ordered Compose files for the `homelab-docker` project and its Bitwarden project path |
| [Root Compose](docker-compose.yml), [apps](apps/), [Caddyfile](proxy/Caddyfile) | Shared infrastructure, service definitions, routes and versioned config |
| [Controller target](.doco-cd.controller.yml) | Manages [doco-cd](deploy/compose.yaml) as the separate `homelab-controller` project. Renovate proposes upgrades through PRs |
| [Key reference](.env.example) | Application variable names and sample values. Live credentials belong in Bitwarden |
| VM data disks and Docker named volumes | Databases, keys and application state |

## Make a change

Edit the relevant app or shared config on a branch. Add new app Compose files to
the production manifest, keeping `docker-compose.yml` first. Relative paths
resolve from the repo root. Keep writable application data outside Git.

Run `./scripts/validate.rb` with Ruby and the Docker Compose plugin installed.
It checks the controller and merged app stack with placeholder values, validates
Caddy's configuration and exercises its reload signal in isolation. See
[versioned configuration reloads](docs/doco-cd.md#reload-versioned-configuration).
CI also checks image manifests. Review the PR and wait for validation before
merging. [Check the deployment](docs/doco-cd.md#check-a-deployment)
on the merged commit in GitHub and use the controller logs to troubleshoot.
