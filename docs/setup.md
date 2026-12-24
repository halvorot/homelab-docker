# Setup Runbook

Manual steps to recreate `homelab-docker` on fresh Proxmox.

## Assumptions

- Domain: `halvorteigen.no`
- VM: Ubuntu Server 24.04
- Repo: `homelab-docker`
- Public ingress: Cloudflare Tunnel
- Private admin access: Tailscale on VM host

## 1. Cloudflare

1. Add `halvorteigen.no` to Cloudflare.
2. Change registrar nameservers to Cloudflare nameservers.
3. Wait until Cloudflare marks domain active.
4. Do not create normal public A records for services.
5. Use Cloudflare Zero Trust Tunnel for service hostnames.

## 2. Proxmox VM

Create VM:

- name: `homelab-docker`
- OS: Ubuntu Server 24.04
- CPU: 2-4 cores
- RAM: 8-16 GB
- disk: 100 GB minimum
- network: `vmbr0`

During Ubuntu install:

- create admin user
- enable OpenSSH
- use static DHCP lease in router, or set static IP later

## 3. Base VM Setup

```bash
sudo apt update
sudo apt upgrade -y
sudo reboot
```

Reconnect:

```bash
ssh <user>@<vm-ip-or-host>
```

Install packages:

```bash
sudo apt install -y git curl ca-certificates gnupg ufw
```

Install docker as described here: https://docs.docker.com/engine/install/ubuntu/

Then

```bash
sudo usermod -aG docker "$USER"
sudo systemctl enable --now docker
```

Log out and back in.

Verify:

```bash
docker version
docker compose version
```

## 4. Tailscale

Install Tailscale on the VM host, not Docker.

```bash
curl -fsSL https://tailscale.com/install.sh | sh
sudo tailscale up
```

Reason:

- keeps admin access working if Docker breaks
- simpler SSH and firewall setup
- better for host recovery

Check IP:

```bash
tailscale ip -4
```

## 5. Firewall

```bash
sudo ufw default deny incoming
sudo ufw default allow outgoing
sudo ufw allow in on tailscale0
sudo ufw allow OpenSSH
sudo ufw enable
sudo ufw status
```

After Tailscale SSH works, optionally remove public SSH:

```bash
sudo ufw delete allow OpenSSH
```

## 6. Folders

```bash
sudo mkdir -p /srv/stacks /srv/data/caddy
sudo chown -R "$USER:$USER" /srv/stacks /srv/data/caddy
```

See [`apps/`](../apps/) for service-specific setup, including any data
directories to prepare before deploying.

## 7. Repository

Follow [controller installation](doco-cd.md#4-install-the-controller-on-the-vm)
to clone the repository once and install the controller on the VM.

## 8. Secrets

Use [`.env.example`](../.env.example) as a key reference for the Bitwarden Secrets Manager project.
Replace sample values and fill in credentials before deploying. Check the
service-specific instructions under `apps/` where available.

Generate random secrets:

```bash
openssl rand -hex 32
```

## 9. Cloudflare Tunnel

In Cloudflare Zero Trust:

1. Go to Networks -> Tunnels.
2. Create tunnel.
3. Name: `homelab-docker`.
4. Choose Docker connector.
5. Copy tunnel token.

Put the tunnel token in `CLOUDFLARED_TOKEN` in Bitwarden. In Cloudflare, route the
public hostnames defined in [the Caddyfile](../proxy/Caddyfile) to
`http://caddy:80`.

## 10. Deployment

Follow the [doco-cd runbook](doco-cd.md). For a fresh VM, create the external
network with `docker network create homelab-docker` and skip the old stack
shutdown. Configure the app data directories before enabling production.
