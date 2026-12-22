#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
COMPOSE_FILE="${REPO_ROOT}/compose.yaml"
ENV_FILE="${REPO_ROOT}/.env"

TAIL_LINES="100"
FOLLOW="false"
SERVICES=()

usage() {
  cat <<'EOF'
Usage: ./scripts/logs.sh [OPTIONS] [SERVICE...]

View logs for the bpdb-monitoring Compose stack without printing environment secrets.

Options:
  -f, --follow       Follow log output
  -n, --tail LINES   Number of lines to show from the end (default: 100)
  -h, --help         Show this help message

Services:
  prometheus | grafana | node-exporter | cadvisor | postgres-exporter
  (Omit service names to view logs for all monitoring services.)
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    -f|--follow)
      FOLLOW="true"
      shift
      ;;
    -n|--tail)
      if [[ $# -lt 2 ]]; then
        echo "[ERROR] --tail requires a numeric argument." >&2
        exit 1
      fi
      TAIL_LINES="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    prometheus|grafana|node-exporter|cadvisor|postgres-exporter)
      SERVICES+=("$1")
      shift
      ;;
    *)
      echo "[ERROR] Unknown option or service: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

ARGS=(--project-directory "${REPO_ROOT}" -f "${COMPOSE_FILE}")
if [[ -f "${ENV_FILE}" ]]; then
  ARGS+=(--env-file "${ENV_FILE}")
fi
ARGS+=(logs --timestamps --tail "${TAIL_LINES}")
if [[ "${FOLLOW}" == "true" ]]; then
  ARGS+=(-f)
fi
if (( ${#SERVICES[@]} > 0 )); then
  ARGS+=("${SERVICES[@]}")
fi

exec docker compose "${ARGS[@]}"
