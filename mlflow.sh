#!/bin/bash

# ==============================================================================
# Hermes MLflow Startup Script (Keycloak OIDC Mode)
# - Dynamic path resolution for Hermes and Python virtual environment.
# - Pinned mlflow-oidc-auth==7.3.5 integration with Keycloak SSO.
# - Automatic Hermes service account seeding in auth.db if missing.
# - Live terminal logging, port conflict check, and clean Ctrl+C shutdown.
# ==============================================================================

set -eo pipefail

# 1. Dynamic Path Resolution
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

if [ -d "$SCRIPT_DIR/hermes-ai-studio-service" ]; then
    HERMES_ROOT="$SCRIPT_DIR"
elif [ -d "$SCRIPT_DIR/../hermes-ai-studio-service" ]; then
    HERMES_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
else
    HERMES_ROOT="/Users/jemishtejani/Downloads/DPH/Hermes"
fi

AI_STUDIO_DIR="${HERMES_ROOT}/hermes-ai-studio-service"
VENV_DIR="${AI_STUDIO_DIR}/.venv"
MLFLOW_DATA_DIR="${HERMES_ROOT}/mlflow_data"
MLFLOW_RUNS_DIR="${MLFLOW_DATA_DIR}/mlruns"
MLFLOW_DB="${MLFLOW_DATA_DIR}/mlflow.db"
AUTH_DB="${MLFLOW_DATA_DIR}/auth.db"

HOST="0.0.0.0"
PORT="9005"
KEYCLOAK_URL="http://127.0.0.1:8080/keycloak"
KEYCLOAK_REALM="default_gmail_5"
OIDC_REALM_URL="${KEYCLOAK_URL}/realms/${KEYCLOAK_REALM}/.well-known/openid-configuration"
OIDC_PLUGIN_VERSION="7.3.5"

# Helper log functions
log_info()  { echo -e "\033[1;34m[INFO]\033[0m $*"; }
log_warn()  { echo -e "\033[1;33m[WARN]\033[0m $*"; }
log_error() { echo -e "\033[1;31m[ERROR]\033[0m $*"; }
log_ok()    { echo -e "\033[1;32m[OK]\033[0m $*"; }

# 2. Check if port 9005 is already in use
EXISTING_PID=$(lsof -ti :"$PORT" -sTCP:LISTEN 2>/dev/null | head -n 1 || true)
if [ -n "$EXISTING_PID" ]; then
    log_warn "Port $PORT is already in use by process PID $EXISTING_PID."
    log_warn "If this is an old MLflow instance, please stop it first using: kill $EXISTING_PID"
    exit 1
fi

# 3. Ensure data directories exist
mkdir -p "$MLFLOW_DATA_DIR" "$MLFLOW_RUNS_DIR"

# 4. Activate Virtual Environment
if [ ! -d "$VENV_DIR" ]; then
    log_error "Virtual environment not found at: $VENV_DIR"
    exit 1
fi

# shellcheck source=/dev/null
. "${VENV_DIR}/bin/activate"

if ! command -v mlflow >/dev/null 2>&1; then
    log_error "'mlflow' executable not found in active virtual environment."
    exit 1
fi

# 5. Ensure Keycloak SSO is reachable (required)
log_info "Probing Keycloak SSO endpoint at ${OIDC_REALM_URL}..."
if ! curl -s -f --connect-timeout 3 "$OIDC_REALM_URL" >/dev/null 2>&1; then
    log_error "Keycloak is NOT reachable at ${OIDC_REALM_URL}. Start Keycloak first and try again."
    exit 1
fi
log_ok "Keycloak is REACHABLE. Starting MLflow with Keycloak SSO on http://${HOST}:${PORT} ..."

# 6. Ensure pinned mlflow-oidc-auth plugin is installed
if ! python -c "import importlib.metadata, sys; sys.exit(0 if importlib.metadata.version('mlflow-oidc-auth') == '${OIDC_PLUGIN_VERSION}' else 1)" >/dev/null 2>&1; then
    log_info "Installing mlflow-oidc-auth==${OIDC_PLUGIN_VERSION} plugin..."
    if command -v uv >/dev/null 2>&1; then
        uv pip install -q "mlflow-oidc-auth==${OIDC_PLUGIN_VERSION}"
    else
        python -m pip install -q "mlflow-oidc-auth==${OIDC_PLUGIN_VERSION}"
    fi
fi

# 7. Configure MLflow & OIDC environment
export PYTHONWARNINGS="ignore::DeprecationWarning:starlette,ignore::DeprecationWarning:authlib"
export MLFLOW_DISABLE_AGENT_HINT=1
export OIDC_DISCOVERY_URL="$OIDC_REALM_URL"
export OIDC_CLIENT_ID="service-mlflow"
export OIDC_CLIENT_SECRET="4TIMN9qJxUhN4uM79sOtbzI3XvRwIZdt"
export OIDC_REDIRECT_URI="http://127.0.0.1:${PORT}/callback"
export OIDC_SCOPE="openid profile email"
export SECRET_KEY="hermes-mlflow-secure-session-key-32-chars"
export OIDC_USERS_DB_URI="sqlite:///${AUTH_DB}"
export OIDC_ADMIN_GROUP_NAME="admin"
export OIDC_GROUP_NAME="authenticated,admin"
export OIDC_GROUP_NAME_PATTERN="*"

# 8. Seed Hermes client service accounts into auth.db (initializes auth.db if fresh)
python - <<'PY' >/dev/null 2>&1 || true
from mlflow_oidc_auth.store import store
from mlflow_oidc_auth import user as user_module

store.populate_groups(["authenticated", "admin"])
for username, display_name in (
    ("service-account-service-mlflow", "Service Account MLflow"),
    ("service-account-service-ai-studio", "Service Account AI Studio"),
    ("service-account-cms-service", "Service Account CMS Service"),
):
    user_module.create_user(username=username, display_name=display_name, is_admin=True, is_service_account=True)
    user_module.update_user(username=username, group_names=["authenticated", "admin"])
PY

# 9. Graceful Ctrl+C shutdown handler
trap 'echo ""; log_info "Shutting down MLflow server..."; kill -TERM "$MLFLOW_PID" 2>/dev/null || true; wait "$MLFLOW_PID" 2>/dev/null || true; log_ok "MLflow stopped."; exit 0' INT TERM

# 10. Start MLflow with live output directly in terminal
mlflow server \
    --app-name oidc-auth \
    --host "$HOST" \
    --port "$PORT" \
    --backend-store-uri "sqlite:///${MLFLOW_DB}" \
    --default-artifact-root "file://${MLFLOW_RUNS_DIR}" \
    --allowed-hosts '*' &
MLFLOW_PID=$!
wait "$MLFLOW_PID"
