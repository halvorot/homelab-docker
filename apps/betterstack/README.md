# Better Stack collector

The Docker VM sends logs and metrics to Better Stack Cloud. The two containers are managed by the normal homelab deployment. Upstream configuration: https://github.com/BetterStackHQ/collector/blob/v1.2.9/docker-compose.yml (image tag 1.2.9).

## Before merging

1. Create the Docker collector in Better Stack Telemetry and copy its collector secret.
2. Add `BETTERSTACK_COLLECTOR_SECRET=<secret>` to the existing GitHub Actions `PLATFORM_ENV` secret. For manual deployments add it to the local `.env`. Never commit the real secret.
3. Do not run the vendor installer alongside this stack. If it was already installed, stop and remove its two containers first (preserve /var/lib/better-stack).
4. Review the privileged host collector and broad read-only host mounts. The Docker socket grants powerful host access even when mounted read-only.

In the Better Stack UI enable host and Docker logs, collector internals, host/OS and process metrics, PostgreSQL, Redis and eBPF host metrics and service map/RED metrics. Leave full/basic distributed tracing and Java tracing disabled initially. No OTLP ports are published. Keep Beszel until the replacement is verified.

## Verification after deployment

Run on the Docker VM:

```sh
docker ps --filter name=better-stack
docker logs --tail 50 better-stack-collector
docker logs --tail 50 better-stack-collector-host
docker stats --no-stream better-stack-collector better-stack-collector-host
```

Confirm host and container metrics and logs appear in Better Stack, verify ingestion quotas and configure independent heartbeat/uptime alerts. Filter sensitive logs before ingestion. The vendor resource defaults cap the two containers at 1 GiB and 2 GiB respectively. State is retained at the vendor's default /var/lib/better-stack, outside the normal /srv/data backup; reconnecting with the collector secret can recreate the deployment, but buffered telemetry is not backed up. No changes to Proxmox or HAOS are included.

For upgrades, review upstream Compose changes and update both image tags together. To roll back, revert the PR through the normal deployment workflow; keep the state directory unless intentionally decommissioning.
