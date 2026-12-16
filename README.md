# homelab-docker

Docker Compose stack for a Proxmox VM, with Caddy, Cloudflare Tunnel, and deployment through a self-hosted GitHub Actions runner.

- [Setup runbook](docs/setup.md) for provisioning, configuration, and deployment.
- [Environment template](.env.example) for shared and app variables.
- [Apps](apps/) for Compose files and service-specific instructions where needed.

Validate Compose configuration with `./scripts/deploy.sh config --quiet`.
Pushes to `main` deploy through [GitHub Actions](.github/workflows/deploy.yml).
