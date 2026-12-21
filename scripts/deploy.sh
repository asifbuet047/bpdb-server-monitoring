#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
COMPOSE_FILE="${REPO_ROOT}/compose.yaml"
ENV_FILE="${REPO_ROOT}/.env"

info() { printf '[INFO]  %s\n' "$*"; }

info "Step 1/4: Running configuration validation..."
"${SCRIPT_DIR}/validate.sh"

info "Step 2/4: Pulling pinned monitoring images..."
docker compose --project-directory "${REPO_ROOT}" -f "${COMPOSE_FILE}" --env-file "${ENV_FILE}" pull

info "Step 3/4: Starting/updating bpdb-monitoring stack (non-destructive to other projects)..."
docker compose --project-directory "${REPO_ROOT}" -f "${COMPOSE_FILE}" --env-file "${ENV_FILE}" up -d --remove-orphans

info "Step 4/4: Checking service status..."
"${SCRIPT_DIR}/status.sh" || true
