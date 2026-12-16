# n8n

On a fresh homelab VM, prepare the PostgreSQL and n8n data directories before
deploying.

```bash
sudo mkdir -p /srv/data/n8n/postgres /srv/data/n8n/n8n
sudo chown "$USER:$USER" /srv/data/n8n/{postgres,n8n}
```
