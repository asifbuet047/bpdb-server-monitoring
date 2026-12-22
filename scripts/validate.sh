#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
COMPOSE_FILE="${REPO_ROOT}/compose.yaml"
ENV_FILE="${REPO_ROOT}/.env"

ERRORS=0

info() { printf '[INFO]  %s\n' "$*"; }
warn() { printf '[WARN]  %s\n' "$*" >&2; }
fail() { printf '[ERROR] %s\n' "$*" >&2; ERRORS=$((ERRORS + 1)); }

info "Validating BPDB monitoring repository at ${REPO_ROOT}"

# 1. Check required commands
if ! command -v docker >/dev/null 2>&1; then
  fail "Required command 'docker' not found in PATH."
elif ! docker compose version >/dev/null 2>&1; then
  fail "'docker compose' plugin is not available."
else
  info "Docker Compose available: $(docker compose version --short 2>/dev/null || docker compose version)"
fi

# 2. Check required repository files
REQUIRED_FILES=(
  "compose.yaml"
  "prometheus/prometheus.yml"
  "prometheus/rules/monitoring-alerts.yml"
  "grafana/provisioning/datasources/prometheus.yml"
  "grafana/provisioning/dashboards/dashboards.yml"
  "dashboards/host-overview.json"
  "dashboards/container-overview.json"
  "dashboards/postgres-overview.json"
)
for rel_path in "${REQUIRED_FILES[@]}"; do
  if [[ ! -f "${REPO_ROOT}/${rel_path}" ]]; then
    fail "Missing required file: ${rel_path}"
  fi
done

# 3. Validate .env presence, permissions, and required variables (without printing secret values)
if [[ ! -f "${ENV_FILE}" ]]; then
  fail "Missing ${ENV_FILE}. Copy .env.example to .env, set strong credentials, and run 'chmod 600 .env'."
else
  if command -v stat >/dev/null 2>&1; then
    ENV_PERM="$(stat -c '%a' "${ENV_FILE}" 2>/dev/null || true)"
    if [[ -n "${ENV_PERM}" && "${ENV_PERM}" != "600" && "${ENV_PERM}" != "400" ]]; then
      warn "${ENV_FILE} has permissions ${ENV_PERM}; recommended permissions are 600 (chmod 600 .env)."
    fi
  fi

  get_env_val() {
    local key="$1"
    local line
    line="$(grep -E "^[[:space:]]*${key}=" "${ENV_FILE}" | tail -n 1 || true)"
    line="${line#*=}"
    line="${line%$'\r'}"
    # Strip matching surrounding quotes if present
    if [[ "${line}" == \"*\" && "${line}" == *\" ]]; then
      line="${line:1:${#line}-2}"
    elif [[ "${line}" == \'*\' && "${line}" == *\' ]]; then
      line="${line:1:${#line}-2}"
    fi
    printf '%s' "${line}"
  }

  ADMIN_USER="$(get_env_val "GF_SECURITY_ADMIN_USER")"
  ADMIN_PASS="$(get_env_val "GF_SECURITY_ADMIN_PASSWORD")"

  if [[ -z "${ADMIN_USER}" ]]; then
    fail "GF_SECURITY_ADMIN_USER is missing or empty in .env."
  else
    info "GF_SECURITY_ADMIN_USER is configured."
  fi

  if [[ -z "${ADMIN_PASS}" ]]; then
    fail "GF_SECURITY_ADMIN_PASSWORD is missing or empty in .env."
  elif [[ "${ADMIN_PASS}" == CHANGE_ME* || "${ADMIN_PASS}" == "admin" || "${ADMIN_PASS}" == "password" ]]; then
    fail "GF_SECURITY_ADMIN_PASSWORD still uses an insecure or placeholder value."
  elif (( ${#ADMIN_PASS} < 16 )); then
    fail "GF_SECURITY_ADMIN_PASSWORD is shorter than 16 characters. Use 'openssl rand -base64 32'."
  else
    info "GF_SECURITY_ADMIN_PASSWORD is set and meets minimum length requirements."
  fi

  PG_NETWORK="$(get_env_val "POSTGRES_DOCKER_NETWORK")"
  PG_URI="$(get_env_val "POSTGRES_EXPORTER_URI")"
  PG_USER="$(get_env_val "POSTGRES_EXPORTER_USER")"
  PG_PASS="$(get_env_val "POSTGRES_EXPORTER_PASSWORD")"

  if [[ -z "${PG_NETWORK}" || "${PG_NETWORK}" == CHANGE_ME* ]]; then
    fail "POSTGRES_DOCKER_NETWORK is missing or still uses a placeholder value in .env."
  else
    info "POSTGRES_DOCKER_NETWORK is configured (${PG_NETWORK})."
    if command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; then
      if docker network inspect "${PG_NETWORK}" >/dev/null 2>&1; then
        info "External Docker network '${PG_NETWORK}' exists."
      else
        warn "External Docker network '${PG_NETWORK}' was not found on this Docker host (expected when validating offline or before DB deployment)."
      fi
    fi
  fi

  if [[ -z "${PG_URI}" || "${PG_URI}" == CHANGE_ME* ]]; then
    fail "POSTGRES_EXPORTER_URI is missing or still uses a placeholder value in .env."
  else
    info "POSTGRES_EXPORTER_URI is configured."
  fi

  if [[ -z "${PG_USER}" || "${PG_USER}" == CHANGE_ME* ]]; then
    fail "POSTGRES_EXPORTER_USER is missing or still uses a placeholder value in .env."
  elif [[ "${PG_USER}" == "postgres" ]]; then
    warn "POSTGRES_EXPORTER_USER is set to 'postgres'. Use a dedicated least-privilege monitoring role (e.g., postgres_exporter with pg_monitor) instead."
  else
    info "POSTGRES_EXPORTER_USER is configured."
  fi

  if [[ -z "${PG_PASS}" ]]; then
    fail "POSTGRES_EXPORTER_PASSWORD is missing or empty in .env."
  elif [[ "${PG_PASS}" == CHANGE_ME* || "${PG_PASS}" == "postgres" || "${PG_PASS}" == "password" || "${PG_PASS}" == "admin" ]]; then
    fail "POSTGRES_EXPORTER_PASSWORD still uses an insecure or placeholder value."
  elif (( ${#PG_PASS} < 16 )); then
    fail "POSTGRES_EXPORTER_PASSWORD is shorter than 16 characters. Use 'openssl rand -base64 32'."
  else
    info "POSTGRES_EXPORTER_PASSWORD is set and meets minimum length requirements."
  fi
fi

# 4. Validate Docker Compose configuration (--quiet prevents printing secret values)
if [[ -f "${ENV_FILE}" ]] && command -v docker >/dev/null 2>&1 && docker compose version >/dev/null 2>&1; then
  if docker compose --project-directory "${REPO_ROOT}" -f "${COMPOSE_FILE}" --env-file "${ENV_FILE}" config --quiet; then
    info "Docker Compose configuration syntax and variable interpolation are valid."
  else
    fail "Docker Compose configuration validation failed."
  fi
fi

# 5. Validate YAML files when tools are installed
YAML_FILES=(
  "${COMPOSE_FILE}"
  "${REPO_ROOT}/prometheus/prometheus.yml"
  "${REPO_ROOT}/prometheus/rules/monitoring-alerts.yml"
  "${REPO_ROOT}/grafana/provisioning/datasources/prometheus.yml"
  "${REPO_ROOT}/grafana/provisioning/dashboards/dashboards.yml"
)

if command -v yamllint >/dev/null 2>&1; then
  if yamllint -d relaxed "${YAML_FILES[@]}"; then
    info "yamllint passed for all YAML files."
  else
    fail "yamllint reported errors."
  fi
elif command -v python3 >/dev/null 2>&1 && python3 -c "import yaml" >/dev/null 2>&1; then
  for yf in "${YAML_FILES[@]}"; do
    if ! python3 -c "import sys, yaml; yaml.safe_load(open(sys.argv[1], encoding='utf-8'))" "${yf}"; then
      fail "YAML parse error in ${yf}"
    fi
  done
  info "Python PyYAML syntax check passed for all YAML files."
else
  warn "Neither yamllint nor python3+PyYAML is installed; skipping standalone YAML lint."
fi

# 6. Validate Grafana dashboard JSON files
JSON_CHECKER=""
if command -v jq >/dev/null 2>&1; then
  JSON_CHECKER="jq"
elif command -v python3 >/dev/null 2>&1; then
  JSON_CHECKER="python3"
fi

if [[ -n "${JSON_CHECKER}" ]]; then
  for jf in "${REPO_ROOT}"/dashboards/*.json; do
    [[ -f "${jf}" ]] || continue
    if [[ "${JSON_CHECKER}" == "jq" ]]; then
      if ! jq empty "${jf}" >/dev/null 2>&1; then
        fail "Invalid JSON in ${jf}"
      fi
    else
      if ! python3 -m json.tool "${jf}" >/dev/null 2>&1; then
        fail "Invalid JSON in ${jf}"
      fi
    fi
  done
  info "Grafana dashboard JSON files are valid (checked with ${JSON_CHECKER})."
else
  warn "Neither jq nor python3 is installed; skipping JSON syntax validation."
fi

# 7. Validate Prometheus config and alert rules if promtool is installed
if command -v promtool >/dev/null 2>&1; then
  if promtool check config "${REPO_ROOT}/prometheus/prometheus.yml" >/dev/null; then
    info "promtool check config passed."
  else
    fail "promtool check config failed."
  fi
  if promtool check rules "${REPO_ROOT}/prometheus/rules/monitoring-alerts.yml" >/dev/null; then
    info "promtool check rules passed."
  else
    fail "promtool check rules failed."
  fi
else
  info "Host promtool not installed (optional); Prometheus will also verify config on startup."
fi

if (( ERRORS > 0 )); then
  printf '[FAILED] Validation completed with %d error(s).\n' "${ERRORS}" >&2
  exit 1
fi

printf '[OK] All validation checks passed.\n'
