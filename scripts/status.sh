#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
COMPOSE_FILE="${REPO_ROOT}/compose.yaml"
ENV_FILE="${REPO_ROOT}/.env"

PROMETHEUS_PORT="9090"
GRAFANA_PORT="3000"
MONITORING_GATEWAY="172.30.250.1"

if [[ -f "${ENV_FILE}" ]]; then
  read_env_default() {
    local key="$1"
    local default_val="$2"
    local val
    val="$(grep -E "^[[:space:]]*${key}=" "${ENV_FILE}" | tail -n 1 | cut -d'=' -f2- | tr -d '\r' || true)"
    val="${val%\"}"
    val="${val#\"}"
    val="${val%\'}"
    val="${val#\'}"
    printf '%s' "${val:-${default_val}}"
  }
  PROMETHEUS_PORT="$(read_env_default "PROMETHEUS_PORT" "${PROMETHEUS_PORT}")"
  GRAFANA_PORT="$(read_env_default "GRAFANA_PORT" "${GRAFANA_PORT}")"
  MONITORING_GATEWAY="$(read_env_default "MONITORING_GATEWAY" "${MONITORING_GATEWAY}")"
fi

echo "=== Docker Compose Services (bpdb-monitoring) ==="
if [[ -f "${ENV_FILE}" ]]; then
  docker compose --project-directory "${REPO_ROOT}" -f "${COMPOSE_FILE}" --env-file "${ENV_FILE}" ps --all
else
  docker compose --project-directory "${REPO_ROOT}" -f "${COMPOSE_FILE}" ps --all
fi

echo
echo "=== Container Health Checks ==="
CONTAINERS=(
  "bpdb-prometheus"
  "bpdb-grafana"
  "bpdb-node-exporter"
  "bpdb-cadvisor"
)

FAILED=0
for name in "${CONTAINERS[@]}"; do
  if ! docker inspect "${name}" >/dev/null 2>&1; then
    printf '  %-20s : MISSING\n' "${name}"
    FAILED=$((FAILED + 1))
    continue
  fi
  state="$(docker inspect --format '{{.State.Status}}' "${name}")"
  health="$(docker inspect --format '{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "${name}")"
  printf '  %-20s : state=%-10s health=%s\n' "${name}" "${state}" "${health}"
  if [[ "${state}" != "running" || ( "${health}" != "healthy" && "${health}" != "starting" && "${health}" != "none" ) ]]; then
    FAILED=$((FAILED + 1))
  fi
done

echo
echo "=== Local Endpoint Availability ==="
check_url() {
  local label="$1"
  local url="$2"
  if command -v curl >/dev/null 2>&1; then
    if curl --silent --show-error --fail --max-time 3 "${url}" >/dev/null 2>&1; then
      printf '  %-20s : OK (%s)\n' "${label}" "${url}"
      return 0
    fi
  elif command -v wget >/dev/null 2>&1; then
    if wget -q --timeout=3 --spider "${url}" >/dev/null 2>&1; then
      printf '  %-20s : OK (%s)\n' "${label}" "${url}"
      return 0
    fi
  else
    printf '  %-20s : SKIPPED (neither curl nor wget installed)\n' "${label}"
    return 0
  fi
  printf '  %-20s : UNREACHABLE (%s)\n' "${label}" "${url}"
  return 1
}

check_url "Prometheus" "http://127.0.0.1:${PROMETHEUS_PORT}/-/healthy" || FAILED=$((FAILED + 1))
check_url "Grafana" "http://127.0.0.1:${GRAFANA_PORT}/api/health" || FAILED=$((FAILED + 1))
check_url "Node Exporter" "http://${MONITORING_GATEWAY}:9100/metrics" || FAILED=$((FAILED + 1))
printf '  %-20s : INTERNAL ONLY (scraped by Prometheus at http://cadvisor:8080/metrics)\n' "cAdvisor"

if (( FAILED > 0 )); then
  echo
  printf '[WARN] %d check(s) reported a non-running, unhealthy, or unreachable component.\n' "${FAILED}" >&2
  exit 1
fi

echo
echo "[OK] All monitoring services are running and local endpoints responded."
