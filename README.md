# homelab-docker

Docker Compose stack for a Proxmox VM, with Caddy, Cloudflare Tunnel, and deployment through doco-cd and Bitwarden Secrets Manager.

- [Setup runbook](docs/setup.md) for provisioning, configuration, and deployment.
- [Environment template](.env.example) for shared and app variables.
- [Apps](apps/) for Compose files and service-specific instructions where needed.

Validate Compose configuration with `./scripts/deploy.sh config --quiet`.
Follow the [migration guide](docs/doco-cd.md) to switch from the runner. GitHub Actions validates changes. Once enabled, doco-cd polls `main` and Bitwarden every two minutes.

## Repository layout

- `docker-compose.yml` defines shared infrastructure. Each app lives under
  `apps/<service>/`. Resolve relative bind mounts from the repository root.
- [Production](.doco-cd.production.yml) deploys the files as one
  `homelab-docker` project. When adding an app, list it in the same order in
  [the validation and fallback script](scripts/deploy.sh). CI checks the order.
- [Controller](deploy/compose.yaml) runs separately on the VM.
  [Probe](.doco-cd.probe.yml) tests secret rotation during migration.
- Keep persistent data in host data directories or named volumes. Store
  config in Git and application credentials in Bitwarden.
