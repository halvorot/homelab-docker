# Repository Guidelines

## Project Structure & Module Organization

Root `docker-compose.yml` defines shared infra: `caddy` and `cloudflared`. App Compose files and service-specific instructions live in `apps/<service>/`. Operational scripts live in `scripts/`. Reverse-proxy config is in `proxy/Caddyfile`. Shared setup instructions live in [`docs/setup.md`](docs/setup.md).

## Build, Test, and Development Commands

The Homelab runs on my homelab server, not on the development machine.
Do not try to run docker commands on the development machine to interact with the homelab.

- `./scripts/validate.rb`: validate all compose files exactly as CI does.

## Coding Style & Naming Conventions

Keep YAML and shell changes small and readable. Match existing formatting. Comment only when intent is not obvious.

## Testing Guidelines

There is no separate unit-test suite in this repo. The required validation step is `./scripts/validate.rb`; run it before opening a PR. Keep checks deterministic and avoid editing live data or services while testing.

## Deployment

GitHub-hosted Actions validate changes. The VM's separate doco-cd controller
polls main and Bitwarden every two minutes. Keep deployments declarative.
Add production Compose files to `.doco-cd.production.yml` in merge order.
Review [the operations guide](docs/doco-cd.md) before touching the controller.

## Security & Config Tips

Keep secrets, local dotenv files and registry credentials out of Git. Use
`.env.example` for Bitwarden key names. Review image tags, published ports
and mounts before merging. A merge to main can deploy on the next poll.
