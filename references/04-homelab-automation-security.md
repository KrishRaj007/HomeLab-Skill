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
- Node Exporter responds on `127.0.0.1:9100`, Docker reports unhealthy containers, and the newest file under `BACKUP_ROOT` is within `BACKUP_MAX_AGE_HOURS` (defaults: `/var/backups/homelab` and 36 hours).

Use `scripts/homelab-healthcheck.sh --json` for machine-readable output. Override backup checks for a different destination or schedule with `BACKUP_ROOT=/path/to/backups BACKUP_MAX_AGE_HOURS=48`. A backup root with no files is reported as `missing`; an unavailable Docker daemon is reported as `unavailable`.

## 6. Bounded Prometheus, Grafana & cAdvisor Stack

The example in [`examples/observability/`](../examples/observability/) runs Prometheus, Grafana, cAdvisor, and Node Exporter with explicit memory/CPU limits. Prometheus keeps at most 15 days or 1 GB of samples. Grafana and Prometheus bind their web UIs to loopback; expose them through Tailscale Serve or an authenticated reverse proxy if remote access is needed. Do not publish them on all host interfaces.

On the Linux host, copy the example to a working directory, create a private `.env` containing `GRAFANA_ADMIN_PASSWORD`, then start it with `docker compose up -d`. Keep `.env` out of Git and rotate the initial Grafana password after first login. The Node Exporter container uses host networking so it can read host metrics; Prometheus reaches it at `host.docker.internal:9100` via the Compose `host-gateway` mapping. It listens on port 9100 on host interfaces, so allow only the monitoring bridge subnet through the host firewall:

```bash
sudo scripts/allow-docker-monitoring.sh --subnet 172.30.50.0/24 --dry-run
sudo scripts/allow-docker-monitoring.sh --subnet 172.30.50.0/24
```

The script defaults to the example bridge subnet (`172.30.50.0/24`); keep that subnet aligned with `examples/observability/docker-compose.yml`. The wider `172.16.0.0/12` range can be used when your Docker address pools require it, but a dedicated subnet grants less access. Docker can install iptables rules that bypass UFW for published container ports. This example does not publish Node Exporter through Docker; Prometheus connects to a host-network service from the bridge. Verify the effective host firewall path on your distro and use the `DOCKER-USER` chain if your Docker firewall backend bypasses UFW.

Inside a Compose network, use service names such as `prometheus:9090` and `cadvisor:8080`. `127.0.0.1` inside a container refers to that same container, not the Docker host or another service. From a container, reach the host through `host.docker.internal`; on Linux, add `host-gateway` as shown in the Compose example. On Windows with Docker Desktop, `host.docker.internal` is provided by Docker Desktop; do not use `127.0.0.1` to reach a host service. If a Tailscale or SSH tunnel runs on Windows, bind its local listener to an address reachable from Docker Desktop and restrict host firewall access to the required Docker subnet. Avoid exposing the tunnel or monitoring ports to the LAN/WAN.

The Compose file marks host filesystem mounts read-only (`:ro`; Node Exporter uses `:ro,rslave`) to prevent writes through those paths. A read-only bind mount of `/var/run` does **not** make the Docker API read-only: access to `/var/run/docker.sock` can still control the daemon. cAdvisor needs that socket to inspect containers, so run this example only on a trusted host and keep the socket unmounted from unrelated services. Do not add `privileged: true` as a shortcut for mount or metrics errors; check the specific cAdvisor requirement first.

## 7. Uptime Kuma Monitor Template

The recommended way to use these checks is to create them in the Uptime Kuma dashboard. This works across supported Uptime Kuma versions and avoids depending on its deprecated JSON backup workflow:

1. In the dashboard, add an **HTTP(s)** monitor. Give it a descriptive name, set the URL to your local health endpoint (for example, `http://127.0.0.1:3000/health`), set **Heartbeat Interval** to `60` seconds and **Retries** to `2`. Set **Heartbeat Retry Interval** to `60` seconds, then save.
2. Add a **Port** monitor for the local TCP service. For PostgreSQL, use hostname `127.0.0.1` and port `5432`. Set **Heartbeat Interval** to `60` seconds and **Retries** to `2`, then save.

Use loopback targets only when the monitored services are reachable from the Uptime Kuma process. If Uptime Kuma runs in a container, `127.0.0.1` refers to that container itself; configure the services or network so the selected endpoints are reachable from Kuma.

[`examples/uptime-kuma-monitors.example.json`](../examples/uptime-kuma-monitors.example.json) is provided as a legacy Uptime Kuma backup-format reference for the same HTTP and TCP checks. It contains no notification channels, credentials, or webhook tokens. JSON backup/restore was deprecated upstream in Uptime Kuma 1.x and removed in 2.x. On a 1.x instance that still has **Settings > Backup > Import**, importing this file may be possible, but this is a deprecated workflow and can change existing monitor configuration; back up the instance first and review the import prompt. Uptime Kuma 2.x cannot import this file through its UI. See the [upstream backup/import notice](https://github.com/louislam/uptime-kuma/issues/4872) for version details.
