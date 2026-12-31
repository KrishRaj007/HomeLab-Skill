# 04 — Homelab Automation, Backups & Security Hardening

## 1. Lock Down SMB to Tailscale Only (UFW Firewall)

Ensure Samba (`445/tcp`) is reachable **only** over the `tailscale0` interface, never on public WAN or untrusted LANs:

```bash
# Allow SSH & Tailscale UDP
sudo ufw allow 41641/udp
sudo ufw allow in on tailscale0 to any port 445 proto tcp
sudo ufw allow in on tailscale0 to any port 22 proto tcp

# Optional: allow LAN discovery only on your trusted local subnet (replace eth0/subnet)
# sudo ufw allow in on eth0 to any port 3702 proto udp   # wsdd2
# sudo ufw allow in on eth0 to any port 5353 proto udp   # Avahi mDNS

sudo ufw enable
sudo ufw status verbose
```

## 2. Enable Tailscale SSH

Manage SSH access via Tailscale ACLs instead of juggling `~/.ssh/authorized_keys` across devices:
```bash
sudo tailscale up --ssh
```

## 3. Automated Backups (Files + PostgreSQL)

Keep `/srv/shared/org` backups separate from PostgreSQL dumps.

### Daily systemd backup

The repository provides [`backup-homelab.sh`](../scripts/backup-homelab.sh), a script that always creates a compressed `pg_dumpall` backup and separately backs up `/srv/shared/org` using either local `rsync` or encrypted `restic`. PostgreSQL dumps are stored under `/var/backups/homelab/pg` and pruned after 14 days. The `rsync` mode mirrors files under `/var/backups/homelab/files/OrgHub`; use `restic` for versioned, encrypted offsite backups.

Create `/etc/homelab-backup.env` as root and set permissions before adding credentials:

```bash
sudo install -o root -g root -m 0600 /dev/null /etc/homelab-backup.env
sudoedit /etc/homelab-backup.env
```

Example settings (replace the repository and password with private values; never commit this file):

```ini
BACKUP_MODE=rsync
SOURCE_DIR=/srv/shared/org
BACKUP_ROOT=/var/backups/homelab
RETENTION_DAYS=14
# For restic mode, set BACKUP_MODE=restic and configure:
# RESTIC_REPOSITORY=sftp:backup-node:/backups/homelab
# RESTIC_PASSWORD=replace-with-a-private-password
```

Install the script and units, then enable the daily 02:00 timer. The timer adds up to 15 minutes of randomized delay; `flock` prevents overlapping runs.

```bash
sudo install -o root -g root -m 0750 scripts/backup-homelab.sh /usr/local/sbin/homelab-backup.sh
sudo install -o root -g root -m 0644 examples/systemd/homelab-backup.service /etc/systemd/system/
sudo install -o root -g root -m 0644 examples/systemd/homelab-backup.timer /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now homelab-backup.timer
```

To run a one-off backup, use `sudo /usr/local/sbin/homelab-backup.sh` or pass `--mode restic` / `--mode rsync` to override the configured file backup mode. Check the run with `systemctl start homelab-backup.service` and `journalctl -u homelab-backup.service`.

## 4. Secrets Hygiene

- **Never** commit Tailscale auth keys (`tskey-auth-...`), Samba passwords, or `.env` files to Git.
- For team-wide secret management across homelab services, consider **Infisical** (`Infisical/infisical`) or encrypted `.env` files.
- Before pushing any homelab config repo to GitHub, scan for leaked secrets:
  ```bash
  trufflehog filesystem . --only-verified
  ```

## 5. Health & Port Monitoring

Run [homelab-healthcheck.sh](../scripts/homelab-healthcheck.sh) manually or via a daily cron/systemd timer to verify:
- `smbd`, `tailscaled`, `wsdd2`, `avahi-daemon`, and `postgresql` are `active`.
- Listening sockets (`ss -tulpn`) match expected ports (`445`, `5432`, etc.).
- Disk usage on `/srv/shared` is below 85%.
- `testparm -s` passes cleanly and `getfacl` on restricted projects does not include `team-internal`.

## 6. Uptime Kuma Monitor Template

The recommended way to use these checks is to create them in the Uptime Kuma dashboard. This works across supported Uptime Kuma versions and avoids depending on its deprecated JSON backup workflow:

1. In the dashboard, add an **HTTP(s)** monitor. Give it a descriptive name, set the URL to your local health endpoint (for example, `http://127.0.0.1:3000/health`), set **Heartbeat Interval** to `60` seconds and **Retries** to `2`. Set **Heartbeat Retry Interval** to `60` seconds, then save.
2. Add a **Port** monitor for the local TCP service. For PostgreSQL, use hostname `127.0.0.1` and port `5432`. Set **Heartbeat Interval** to `60` seconds and **Retries** to `2`, then save.

Use loopback targets only when the monitored services are reachable from the Uptime Kuma process. If Uptime Kuma runs in a container, `127.0.0.1` refers to that container itself; configure the services or network so the selected endpoints are reachable from Kuma.

[`examples/uptime-kuma-monitors.example.json`](../examples/uptime-kuma-monitors.example.json) is provided as a legacy Uptime Kuma backup-format reference for the same HTTP and TCP checks. It contains no notification channels, credentials, or webhook tokens. JSON backup/restore was deprecated upstream in Uptime Kuma 1.x and removed in 2.x. On a 1.x instance that still has **Settings > Backup > Import**, importing this file may be possible, but this is a deprecated workflow and can change existing monitor configuration; back up the instance first and review the import prompt. Uptime Kuma 2.x cannot import this file through its UI. See the [upstream backup/import notice](https://github.com/louislam/uptime-kuma/issues/4872) for version details.
