#!/usr/bin/env bash
# Run Filebrowser on localhost and expose it privately through Tailscale Serve.
set -euo pipefail

readonly CONTAINER_NAME="filebrowser"
readonly IMAGE="filebrowser/filebrowser:latest"
readonly DATA_DIR="/srv/shared/org"
readonly CONFIG_DIR="/opt/filebrowser"
readonly DATABASE="${CONFIG_DIR}/filebrowser.db"
readonly LOCAL_URL="http://127.0.0.1:8080"
readonly HTTPS_PORT="8443"

die() {
  echo "Error: $*" >&2
  exit 1
}

for command_name in docker tailscale python3; do
  command -v "$command_name" >/dev/null 2>&1 || die "${command_name} is required but not installed."
done

docker info >/dev/null 2>&1 || die "Docker is unavailable. Run this script with sudo or ensure the Docker daemon is running."

[[ -d "$DATA_DIR" ]] || die "Filebrowser data directory does not exist: ${DATA_DIR}"

tailscale status --json >/dev/null 2>&1 || die "Tailscale is not connected. Connect this node before running the script."

echo "Preparing persistent Filebrowser database..."
install -d -m 0750 "$CONFIG_DIR"
touch "$DATABASE"

echo "Replacing the Filebrowser container with a localhost-only binding..."
if docker container inspect "$CONTAINER_NAME" >/dev/null 2>&1; then
  docker rm -f "$CONTAINER_NAME" >/dev/null
fi

docker run -d \
  --name "$CONTAINER_NAME" \
  --restart unless-stopped \
  -p 127.0.0.1:8080:80 \
  -v "${DATA_DIR}:/srv" \
  -v "${DATABASE}:/database/filebrowser.db" \
  "$IMAGE" >/dev/null

echo "Configuring private HTTPS access through Tailscale Serve..."
tailscale serve --bg --https="$HTTPS_PORT" "$LOCAL_URL"

dns_name="$(tailscale status --json | python3 -c 'import json, sys; print(json.load(sys.stdin)["Self"]["DNSName"].rstrip("."))')" \
  || die "Could not read this node's Tailscale DNS name."
[[ -n "$dns_name" ]] || die "Tailscale did not report a DNS name for this node."

echo "Filebrowser is available at: https://${dns_name}:${HTTPS_PORT}"
