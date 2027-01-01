#!/usr/bin/env bash
# Quick health check for NAS-NODE services, observability, backups, and ACLs.
set -euo pipefail

json_output=false
for arg in "$@"; do
  case "$arg" in
    --json) json_output=true ;;
    *) printf 'Usage: %s [--json]\n' "$0" >&2; exit 2 ;;
  esac
done

service_names=()
service_statuses=()
unit_files=$(systemctl list-unit-files 2>/dev/null || true)
for svc in smbd tailscaled wsdd2 avahi-daemon postgresql; do
  if grep -q "^${svc}\\.service" <<<"$unit_files"; then
    status=$(systemctl is-active "$svc" 2>/dev/null || true)
    service_names+=("$svc")
    service_statuses+=("$status")
  fi
done

tailscale_ipv4=$(tailscale ip -4 2>/dev/null || true)
tailscale_ipv4=${tailscale_ipv4//$'\n'/}

disk_used_pct=$(df -P /srv/shared 2>/dev/null | awk 'NR == 2 { sub(/%$/, "", $5); print $5; exit }') || true
if [[ ! "$disk_used_pct" =~ ^[0-9]+$ ]]; then
  disk_used_pct=$(df -P / | awk 'NR == 2 { sub(/%$/, "", $5); print $5; exit }') || true
fi
[[ "$disk_used_pct" =~ ^[0-9]+$ ]] || disk_used_pct=0

testparm_ok=false
if command -v testparm >/dev/null 2>&1; then
  if [[ "$json_output" == true ]]; then
    testparm -s >/dev/null 2>&1 && testparm_ok=true
  else
    sudo testparm -s >/dev/null 2>&1 && testparm_ok=true
  fi
fi

node_exporter_status=unavailable
if command -v curl >/dev/null 2>&1; then
  if curl --fail --silent --max-time 3 http://127.0.0.1:9100/metrics >/dev/null; then
    node_exporter_status=active
  else
    node_exporter_status=inactive
  fi
elif ss -ltn 2>/dev/null | grep -qE '(^|[.:])9100[[:space:]]'; then
  node_exporter_status=listening
fi

docker_status=unavailable
docker_unhealthy=()
if command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; then
  docker_status=healthy
  mapfile -t docker_unhealthy < <(docker ps --filter health=unhealthy --format '{{.Names}}' 2>/dev/null || true)
  if ((${#docker_unhealthy[@]} > 0)); then
    docker_status=unhealthy
  fi
fi

backup_root=${BACKUP_ROOT:-/var/backups/homelab}
backup_max_age_hours=${BACKUP_MAX_AGE_HOURS:-36}
backup_status=missing
backup_age_hours=
if [[ "$backup_max_age_hours" =~ ^[1-9][0-9]*$ && -d "$backup_root" ]]; then
  newest_backup=$(find "$backup_root" -type f -printf '%T@\n' 2>/dev/null | sort -nr | head -n 1 || true)
  if [[ "$newest_backup" =~ ^[0-9]+(\.[0-9]+)?$ ]]; then
    now_epoch=$(date +%s)
    backup_age_hours=$(( (now_epoch - ${newest_backup%.*}) / 3600 ))
    if ((backup_age_hours <= backup_max_age_hours)); then
      backup_status=fresh
    else
      backup_status=stale
    fi
  fi
else
  backup_status=unavailable
fi

acl_warnings=()
project_names=()
project_statuses=()
for proj in /srv/shared/org/07-Projects/*; do
  [[ -d "$proj" ]] || continue
  base=$(basename "$proj")
  [[ "$base" == "00-Project-Template" ]] && continue
  project_names+=("$base")
  if getfacl -p "$proj" 2>/dev/null | grep -q "group:team-internal"; then
    acl_warnings+=("$base")
    project_statuses+=("warn")
  else
    project_statuses+=("ok")
  fi
done

if [[ "$json_output" == true ]]; then
  python3 - "$tailscale_ipv4" "$disk_used_pct" "$testparm_ok" \
    "$node_exporter_status" "$docker_status" "$backup_status" "${backup_age_hours:-}" \
    "${#service_names[@]}" "${service_names[@]}" "${service_statuses[@]}" \
    "${#docker_unhealthy[@]}" "${docker_unhealthy[@]}" \
    "${#acl_warnings[@]}" "${acl_warnings[@]}" <<'PY'
import json
import sys

args = sys.argv[1:]
tailscale_ipv4, disk_used_pct, testparm_ok, node_exporter, docker_status, backup_status, backup_age = args[:7]
service_count = int(args[7])
cursor = 8
service_names = args[cursor : cursor + service_count]
cursor += service_count
service_states = args[cursor : cursor + service_count]
cursor += service_count
docker_count = int(args[cursor])
cursor += 1
docker_unhealthy = args[cursor : cursor + docker_count]
cursor += docker_count
warning_count = int(args[cursor])
cursor += 1
acl_warnings = args[cursor : cursor + warning_count]

result = {
    "services": dict(zip(service_names, service_states)),
    "tailscale_ipv4": tailscale_ipv4 or None,
    "disk_used_pct": int(disk_used_pct),
    "testparm_ok": testparm_ok == "true",
    "node_exporter": node_exporter,
    "docker": {"status": docker_status, "unhealthy_containers": docker_unhealthy},
    "backup": {"status": backup_status, "age_hours": int(backup_age) if backup_age else None},
    "acl_warnings": acl_warnings,
}
print(json.dumps(result))
PY
  exit
fi

echo "=== Service Status ==="
for i in "${!service_names[@]}"; do
  printf '  %-15s : %s\n' "${service_names[$i]}" "${service_statuses[$i]}"
done

printf '\n=== Tailscale IPv4 ===\n'
if [[ -n "$tailscale_ipv4" ]]; then printf '  %s\n' "$tailscale_ipv4"; else echo '  Tailscale not connected'; fi

printf '\n=== Disk Usage (/srv/shared) ===\n'
df -h /srv/shared 2>/dev/null || df -h /

printf '\n=== Samba Config Check ===\n'
if command -v testparm >/dev/null 2>&1; then
  [[ "$testparm_ok" == true ]] && echo '  testparm: OK' || echo '  testparm: FAILED'
fi

printf '\n=== Observability & Docker ===\n'
printf '  Node Exporter : %s (127.0.0.1:9100)\n' "$node_exporter_status"
printf '  Docker        : %s\n' "$docker_status"
for name in "${docker_unhealthy[@]}"; do printf '  [UNHEALTHY] %s\n' "$name"; done

printf '\n=== Backup Freshness ===\n'
printf '  %s : %s' "$backup_root" "$backup_status"
[[ -n "$backup_age_hours" ]] && printf ' (%s hours old)' "$backup_age_hours"
printf '\n'

printf '\n=== Listening Ports (SMB / DB / SSH / Node Exporter) ===\n'
ss -tulpn | grep -E ':445|:5432|:22|:8080|:9100' || true

printf '\n=== Project ACL Isolation Check ===\n'
for i in "${!project_names[@]}"; do
  if [[ "${project_statuses[$i]}" == warn ]]; then
    printf '  [WARN] %s still has team-internal ACL!\n' "${project_names[$i]}"
  else
    printf '  [OK]   %s is isolated from team-internal\n' "${project_names[$i]}"
  fi
done
