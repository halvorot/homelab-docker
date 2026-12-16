# Hermes Agent v1.0

Fresh install: Hermes Webapp + Slack Socket Mode + direct ChatGPT/Codex
subscription inference + dedicated SearXNG. Nous OAuth protects Webapp access;
it is separate from model selection. No host ports or Docker socket are exposed.

## Configuration

- The Hermes 1.0 image version is pinned in [Compose](compose.yaml).
- `/srv/data/hermes` mounts at `/opt/data`: credentials, config, memory,
  sessions, skills, browser state, and logs. Keep it on native local storage.
- `apps/hermes/managed/config.yaml` mounts read-only under `/etc/hermes`.
  Upstream managed scope merges its leaves over setup-generated configuration.
  Change these settings through Git; other settings stay editable in Hermes.
- Caddy proxies the Webapp at port `9120`. Slack connects through outbound
  Socket Mode.
- Keep the image's entrypoint and default root bootstrap. s6 initializes the
  volume and drops services to UID/GID `10000` (overridable with `HERMES_UID` /
  `HERMES_GID`). Do not add `user:`, privileged mode, or the Docker socket.
- The local terminal backend executes **inside this container**. Its writable
  persistent directory is `/opt/data`; it has outbound internet access.
- Unattended tool-loop hard stops and secret redaction are enabled. Keep approval
  controls enabled; do not enable `/yolo` for routine operation.

## 1. Prepare the install

On the homelab VM, create the data directory for the fresh instance.

```sh
sudo mkdir -m 0700 /srv/data/hermes
```

Generate a secret with `openssl rand -hex 32` and set `HERMES_SEARXNG_SECRET`
in the deployment configuration. See the
[shared setup runbook](../../docs/setup.md#8-secrets).

Create a [Nous account](https://portal.nousresearch.com/) for Webapp sign-in.
The setup below uses a ChatGPT/Codex subscription for inference.

Add the Cloudflare Tunnel hostname mapping.

```text
hermes.halvorteigen.no -> http://caddy:80
```

If you use Cloudflare Access, restrict the policy to your account and verify
that your browser can reach `/auth/callback`.

## 2. Deploy

Run the [deploy workflow](../../.github/workflows/deploy.yml) and wait for its
deploy job to finish. The Webapp may return HTTP 502 until OAuth registration
is complete. The container CLI is available for the next step.

## 3. Register Nous Webapp sign-in

```sh
docker exec -it hermes hermes auth add nous
docker exec -it hermes hermes webapp register \
  --public-url https://hermes.halvorteigen.no
```

Complete the Nous login using the browser instructions. Use `auth add nous`,
not `setup --portal`: the latter selects Nous inference and enables its paid
Tool Gateway. The Webapp registration persists under
`/srv/data/hermes/webapp/sign-in-registration.json`.

Nous login also records Nous as an active provider. Configure Codex **after**
this login in the next step. The managed Webapp host, port, public URL, and OAuth
provider are already set.

## 4. Configure Codex inference

On the server:

```sh
docker exec hermes hermes --version
docker exec -it hermes hermes setup
```

Verify the version matches the Compose image tag. Choose the ChatGPT/Codex subscription option, complete
its browser/device-code sign-in, and select an available Codex model in the
wizard. No OpenAI API key is needed. v1.0 setup focuses on the model provider;
tools and messaging have separate commands below.

Verify the explicit model provider is `openai-codex`:

```sh
docker exec hermes hermes config get model.provider
```

If needed, select ChatGPT/Codex again with `docker exec -it hermes hermes model`.
Repeat this check after adding or refreshing provider credentials.

## 5. Trust Caddy's exact address

Get Caddy's address on the existing internal backend network:

```sh
docker inspect caddy \
  --format '{{with index .NetworkSettings.Networks "hermes-backend"}}{{.IPAddress}}{{end}}'
```

Set that **exact address** as a list (replace the example IP):

```sh
docker exec hermes hermes config set dashboard.trusted_proxies '["172.20.0.5"]'
```

The CLI updates `/srv/data/hermes/config.yaml` while preserving other keys.

This lets Hermes honor Caddy's HTTPS forwarding and issue secure OAuth cookies.
Never trust `*`, `0.0.0.0/0`, or `::/0`. Recheck after Caddy is recreated; if its
address changes, update this list and restart Hermes. Trust only Caddy's exact
IP, since `9router` also joins the backend network.

## 6. Configure tools

```sh
docker exec -it hermes hermes tools
```

Enable the tools you intend to use. Terminal execution is pinned to `local`
(inside Docker); web search is pinned to SearXNG at
`http://hermes-searxng:8080`. Browser routing is pinned to local Chromium. Leave the Nous Tool Gateway
disabled for this Codex/SearXNG setup.

SearXNG provides search, not full-page extraction. Browser tools can inspect
pages. To enable `web_extract`, configure a separate `web.extract_backend`
through Hermes; it may require credentials. Web routing otherwise stays on
SearXNG. Do not select a paid extraction service unless wanted.

## 7. Connect Slack

Generate the Slack app manifest on the homelab VM.

```sh
docker exec hermes hermes slack manifest --agent-view --write
sudo cat /srv/data/hermes/slack-manifest.json
```

In <https://api.slack.com/apps>, create an app **From an app manifest** and paste
that JSON. Install the app into your workspace. Obtain:

- Bot token (`xoxb-`), from OAuth & Permissions.
- App-level token (`xapp-`), with `connections:write`, from Basic Information.
- Your Slack Member ID, from your profile → More → Copy member ID.

Then run:

```sh
docker exec -it hermes hermes gateway setup
```

Select Slack. Enter both tokens and restrict allowed users to **your exact
Slack Member ID**. The resulting `/srv/data/hermes/.env` must contain
`SLACK_BOT_TOKEN`, `SLACK_APP_TOKEN`, and `SLACK_ALLOWED_USERS`; optional
`SLACK_HOME_CHANNEL` selects the destination for scheduled messages.
Keep `.env` mode `0600`; do not print, commit, or copy it into this repository.
Do not install a host gateway service; Docker/s6 manages this instance.

Invite the bot only into intended channels (`/invite @YourBot`). Keep mention
requirements and approval controls enabled. For Codex in Slack, use reasoning
`high` or lower initially, as the Slack guide recommends.

## 8. Restart and verify

```sh
docker restart hermes
docker exec hermes hermes webapp --status
docker exec hermes hermes doctor
docker exec hermes curl -fsS http://127.0.0.1:9120/api/health
docker inspect --format '{{.State.Health.Status}}' hermes
docker logs --tail 100 hermes
```

Allow startup time; rerun status/health if necessary. Expected:

- Docker reports the container as `healthy`.
- `hermes doctor` reports the `/etc/hermes` managed config. Review actionable
  errors; missing optional services need not be enabled.
- Open <https://hermes.halvorteigen.no> in a private browser window: it requires
  Nous login and admits the account that registered the Webapp.
- Sign in; send a model test message and ask for a web search. Confirm Codex and
  SearXNG work. Test the browser if enabled.
- DM the Slack bot, then test an @mention in an invited channel. An unlisted
  Slack user must not be able to operate the agent.

`/api/health` and `/api/status` are intentionally public diagnostics;
verify an actual chat/API operation requires authentication, not those paths.

## Hermes 1.0 references

- [Release](https://github.com/NousResearch/hermes-agent/releases/tag/v1.0.0)
- [Docker](https://github.com/NousResearch/hermes-agent/blob/v1.0.0/website/docs/user-guide/docker.md)
- [Managed scope](https://github.com/NousResearch/hermes-agent/blob/v1.0.0/website/docs/user-guide/managed-scope.md)
- [Webapp authentication](https://github.com/NousResearch/hermes-agent/blob/v1.0.0/website/docs/user-guide/features/webapp-auth.md)
- [Slack](https://github.com/NousResearch/hermes-agent/blob/v1.0.0/website/docs/user-guide/messaging/slack.md)
- [Configuration](https://github.com/NousResearch/hermes-agent/blob/v1.0.0/website/docs/user-guide/configuration.md)
