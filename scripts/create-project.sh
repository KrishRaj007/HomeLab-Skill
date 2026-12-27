#!/usr/bin/env bash
# Provision an isolated OrgHub project folder with its own Linux group and clean ACLs.
# Usage: ./create-project.sh [--dry-run|-n] <ProjectName> [user1 user2 ...]
set -euo pipefail

DRY_RUN=false
if [[ ${1:-} == "--dry-run" || ${1:-} == "-n" ]]; then
  DRY_RUN=true
  shift
fi

if [[ $# -lt 1 ]]; then
  echo "Usage: $0 [--dry-run|-n] <ProjectName> [users...]" >&2
  exit 1
fi

if [[ $EUID -ne 0 && $DRY_RUN != true ]]; then
  echo "Run as root: sudo $0 <ProjectName> [users...]" >&2
  exit 1
fi

PROJECT_NAME="$1"
shift
USERS=("$@")

SLUG="$(echo "$PROJECT_NAME" | tr '[:upper:]' '[:lower:]' | tr -cd 'a-z0-9-')"
GROUP_NAME="proj-${SLUG}"
BASE_PROJECTS="/srv/shared/org/07-Projects"
TEMPLATE_DIR="${BASE_PROJECTS}/00-Project-Template"
PROJECT_DIR="${BASE_PROJECTS}/${PROJECT_NAME}"
OWNER_USER="${OWNER_USER:-nasadmin}"

run() {
  if [[ $DRY_RUN == true ]]; then
    printf '[DRY-RUN]'
    printf ' %q' "$@"
    printf '\n'
  else
    "$@"
  fi
}

echo "[1/4] Creating project group: $GROUP_NAME"
run groupadd -f "$GROUP_NAME"

for u in "${USERS[@]}"; do
  if id "$u" &>/dev/null; then
    run usermod -aG "$GROUP_NAME" "$u"
    if [[ $DRY_RUN == true ]]; then
      echo "  [DRY-RUN] Would add $u to $GROUP_NAME"
    else
      echo "  + Added $u to $GROUP_NAME"
    fi
  else
    echo "  ! Warning: user '$u' not found, skipping."
  fi
done

echo "[2/4] Creating $PROJECT_DIR from template..."
if [[ -d "$PROJECT_DIR" ]]; then
  echo "Directory $PROJECT_DIR already exists; updating permissions only."
else
  run cp -r "$TEMPLATE_DIR" "$PROJECT_DIR"
fi

echo "[3/4] Stripping inherited team-internal ACLs and applying $GROUP_NAME..."
run setfacl -R -b "$PROJECT_DIR"
run chown -R "${OWNER_USER}:${GROUP_NAME}" "$PROJECT_DIR"
run chmod -R 2770 "$PROJECT_DIR"
run setfacl -R -m "g:${GROUP_NAME}:rwX" "$PROJECT_DIR"
run setfacl -R -d -m "u::rwx,g::rwx,g:${GROUP_NAME}:rwx,m::rwx,o::---" "$PROJECT_DIR"

echo "[4/4] Verifying ACLs..."
run getfacl "$PROJECT_DIR"
if [[ $DRY_RUN == true ]]; then
  echo "Dry run complete for project '$PROJECT_NAME' and group '$GROUP_NAME'."
else
  echo "Project '$PROJECT_NAME' provisioned with isolated group '$GROUP_NAME'."
fi