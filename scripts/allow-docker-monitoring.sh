#!/usr/bin/env bash
# Allow the chosen Docker monitoring subnet to reach host Node Exporter.
set -euo pipefail

SUBNET="${DOCKER_MONITORING_SUBNET:-172.30.50.0/24}"
DRY_RUN=false

usage() {
  printf 'Usage: sudo %s [--subnet CIDR] [--dry-run] [-h|--help]\n' "$0"
  printf 'Defaults to DOCKER_MONITORING_SUBNET or %s.\n' "$SUBNET"
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --subnet)
      [[ $# -ge 2 && -n "${2:-}" ]] || { echo 'Error: --subnet requires a CIDR.' >&2; exit 2; }
      SUBNET="$2"
      shift 2
      ;;
    --subnet=*) SUBNET="${1#*=}"; shift ;;
    --dry-run) DRY_RUN=true; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Error: unknown option '$1'." >&2; usage >&2; exit 2 ;;
  esac
done

if [[ ! "$SUBNET" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}/([0-9]|[12][0-9]|3[0-2])$ ]]; then
  echo "Error: invalid IPv4 CIDR '$SUBNET'." >&2
  exit 2
fi
if [[ "$DRY_RUN" == false && $EUID -ne 0 ]]; then
  echo "Run as root: sudo $0" >&2
  exit 1
fi
if [[ "$DRY_RUN" == false ]] && ! command -v ufw >/dev/null 2>&1; then
  echo "Error: 'ufw' is not installed." >&2
  exit 1
fi

if [[ "$DRY_RUN" == true ]]; then
  printf '[dry-run] ufw allow from %q to any port 9100 proto tcp\n' "$SUBNET"
else
  ufw allow from "$SUBNET" to any port 9100 proto tcp
fi
