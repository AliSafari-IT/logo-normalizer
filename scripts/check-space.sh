#!/usr/bin/env bash
#
# Checks the VPS has enough free disk space for a deploy (runs ON the VPS).
# The "Deploy to VPS" workflow sends it over SSH before anything else;
# vps-deploy.sh and redeploy.ps1 run it too.
#
# When space is low it removes logo-normalizer images that no container uses,
# plus build cache older than a day, and checks again. Exit 1: still not enough,
# so don't deploy. The VPS is shared: volumes, containers, logs and other apps'
# images are never touched.
#
set -euo pipefail

MIN_FREE_GB="${DEPLOY_MIN_FREE_GB:-5}"
REPO="ghcr.io/alisafari-it/logo-normalizer"
LOCK_FILE="${DEPLOY_LOCK_FILE:-/var/repos/logo-normalizer/.vps-deploy.lock}"

if [[ ! "$MIN_FREE_GB" =~ ^[1-9][0-9]*$ ]]; then
  echo "FATAL: DEPLOY_MIN_FREE_GB must be a whole number of at least 1." >&2
  exit 1
fi

# Whole GB free where Docker keeps its data; 0 (so: no deploy) if unreadable.
free_gb() {
  local root free
  root="$(docker info -f '{{.DockerRootDir}}')" || root=""
  free="$(df -BG --output=avail "${root:-/}" | tail -n 1 | tr -dc '0-9')" || free=""
  echo "${free:-0}"
}

remove_unused_images() {
  local used ref
  used="$(docker ps -a --format '{{.Image}}')" || return 0
  while IFS= read -r ref; do
    if [[ "$ref" != "$REPO":* ]] || grep -qxF -- "$ref" <<<"$used"; then
      continue
    fi
    # No --force: Docker itself refuses an image that a container uses.
    docker image rm "$ref" >/dev/null 2>&1 || true
  done < <(docker image ls --format '{{.Repository}}:{{.Tag}}')
}

free="$(free_gb)"
echo "[disk] ${free} GB free, ${MIN_FREE_GB} GB needed."
if (( free < MIN_FREE_GB )); then
  echo "[disk] Too little space: removing unused logo-normalizer images and old build cache..."
  (
    # A deploy in progress may have pulled an image that no container uses yet.
    flock -n 8 || { echo "[disk] Another deploy is running; leaving its images alone."; exit 0; }
    remove_unused_images
  ) 8>"$LOCK_FILE" || true
  docker builder prune -f --filter until=24h >/dev/null 2>&1 || true
  free="$(free_gb)"
  echo "[disk] ${free} GB free after the clean-up."
fi
if (( free < MIN_FREE_GB )); then
  echo "FATAL: only ${free} GB free on the VPS, ${MIN_FREE_GB} GB needed. Nothing was deployed; the running version stays." >&2
  exit 1
fi
