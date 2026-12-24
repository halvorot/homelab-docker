# n8n

On a fresh homelab VM, prepare the PostgreSQL and n8n data directories before
deploying.

```bash
sudo mkdir -p /srv/data/n8n/{postgres,n8n,sandbox-tls}
sudo chown 1000:1000 /srv/data/n8n/n8n
```

The PostgreSQL entrypoint initializes its own directory. The role creation
script runs only on the first start with an empty database. Choose distinct
database and application roles with simple identifiers and use a hex password
for the application role because the init script interpolates it into SQL.

When restoring, recover PostgreSQL, the n8n directory (including its encryption
key) and sandbox TLS together before deployment. Match the database roles
and passwords to the restored database. The sandbox certificate job should
exit successfully before the API starts.
