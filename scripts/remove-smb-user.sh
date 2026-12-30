#!/usr/bin/env bash
# Offboard an eOzka/OrgHub Samba user without deleting project files.
# Usage: sudo ./remove-smb-user.sh <username>
set -euo pipefail

if [[ $EUID -ne 0 ]]; then
  echo "Run as root: sudo $0 <username>" >&2
  exit 1
fi

if [[ $# -ne 1 ]]; then
  echo "Usage: sudo $0 <username>" >&2
  exit 1
fi

USERNAME="$1"
OWNER_USER="${OWNER_USER:-nasadmin}"

if [[ "$USERNAME" == "root" || "$USERNAME" == "$OWNER_USER" ]]; then
  echo "Refusing to offboard protected account '$USERNAME'." >&2
  exit 1
fi

if command -v pdbedit &>/dev/null && pdbedit -L 2>/dev/null | cut -d: -f1 | grep -qx "$USERNAME"; then
  smbpasswd -x "$USERNAME"
  echo "Removed Samba credentials for '$USERNAME'."
else
  echo "No Samba account found for '$USERNAME'; skipping smbpasswd -x."
fi

if id "$USERNAME" &>/dev/null; then
  usermod -L "$USERNAME"
  for grp in $(id -nG "$USERNAME"); do
    if [[ "$grp" == "team-internal" || "$grp" == proj-* ]]; then
      gpasswd -d "$USERNAME" "$grp" >/dev/null || true
      echo "Removed '$USERNAME' from group '$grp'."
    fi
  done
  echo "Locked Linux account '$USERNAME'."
else
  echo "Linux user '$USERNAME' does not exist; skipping lock and group removal."
fi

echo "Done! Remember to revoke '$USERNAME' access in the Tailscale Admin Console."
