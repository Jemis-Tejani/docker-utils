#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# Toggle local OPAL / OPA policy enforcement without dirtying git.
# Writes spark.policy.validate into the gitignored config/spark/spark-defaults.local.conf,
# starts/stops the `policy` compose profile, and recreates spark-lakehouse.
#
# Usage:
#   ./scripts/policy-mode.sh on      # Start OPAL/OPA + enable spark.policy.validate=true
#   ./scripts/policy-mode.sh off     # Stop OPAL/OPA  + set spark.policy.validate=false
#   ./scripts/policy-mode.sh status  # Show current OPAL/OPA & Spark policy status
# ==============================================================================

readonly ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
readonly LOCAL_CONF="$ROOT/config/spark/spark-defaults.local.conf"
readonly COMPOSE_FILE="$ROOT/docker-compose.yml"

set_spark_policy_flag() {
  local value="$1"
  mkdir -p "$(dirname "$LOCAL_CONF")"
  touch "$LOCAL_CONF"
  if grep -qE '^spark\.policy\.validate=' "$LOCAL_CONF"; then
    sed -i '' -E "s|^spark\.policy\.validate=.*|spark.policy.validate=${value}|" "$LOCAL_CONF"
  else
    printf '\n# Managed by scripts/policy-mode.sh\nspark.policy.validate=%s\n' "$value" >> "$LOCAL_CONF"
  fi
}

get_spark_policy_flag() {
  if [[ -f "$LOCAL_CONF" ]] && grep -qE '^spark\.policy\.validate=' "$LOCAL_CONF"; then
    grep -E '^spark\.policy\.validate=' "$LOCAL_CONF" | tail -n1 | cut -d= -f2
  else
    grep -E '^spark\.policy\.validate=' "$ROOT/config/spark/spark-defaults.conf" | tail -n1 | cut -d= -f2 || echo "unknown"
  fi
}

show_status() {
  local flag
  flag="$(get_spark_policy_flag)"
  printf 'spark.policy.validate = %s (source: spark-defaults.local.conf overlay)\n' "$flag"
  docker ps -a --filter "name=local-opal-" --format '  {{.Names}}: {{.Status}}'
  if curl -sf -m 2 http://127.0.0.1:8181/health >/dev/null 2>&1; then
    local ver
    ver="$(curl -sf -m 2 http://127.0.0.1:8181/v1/data/iidrak/policy_data/version 2>/dev/null || echo '')"
    printf '  OPA (:8181): reachable | policy_version=%s\n' "${ver:-unknown}"
  else
    printf '  OPA (:8181): not running\n'
  fi
}

cmd="${1:-status}"
case "$cmd" in
  on)
    echo "🟢 Enabling OPAL/OPA policy mode..."
    set_spark_policy_flag "true"
    docker compose -f "$COMPOSE_FILE" --profile policy up -d opal-policy-init opal-server opal-client
    docker compose -f "$COMPOSE_FILE" up -d --force-recreate spark-lakehouse
    echo "⏳ Waiting for OPA (:8181) health..."
    for _ in $(seq 1 15); do
      if curl -sf -m 2 http://127.0.0.1:8181/health >/dev/null 2>&1; then
        break
      fi
      sleep 2
    done
    show_status
    ;;
  off)
    echo "⚪ Disabling OPAL/OPA policy mode (freeing RAM)..."
    set_spark_policy_flag "false"
    docker compose -f "$COMPOSE_FILE" --profile policy stop opal-client opal-server opal-policy-init
    docker compose -f "$COMPOSE_FILE" up -d --force-recreate spark-lakehouse
    show_status
    ;;
  status)
    show_status
    ;;
  *)
    echo "Usage: $0 {on|off|status}" >&2
    exit 1
    ;;
esac
