This bootstrap installs Docker if needed, starts PostgreSQL and n8n on Ubuntu 26.04 x86_64, and schedules daily database backups with 14-day retention. The server generates all secrets on first setup and stores them in `/opt/om-platform/.env`. Back up that file somewhere safe.

n8n binds only to the private network and is reached through a separately configured Cloudflare Tunnel. Once the setup repository is public, run this command as root.

```bash
curl -fsSL https://raw.githubusercontent.com/orthomarketing-agency/om-server-setup/main/setup.sh | bash
```
