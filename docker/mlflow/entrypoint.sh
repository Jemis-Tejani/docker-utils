#!/usr/bin/env bash
# Entrypoint for local-mlflow-tracking:
# - Bridges loopback Keycloak URLs (localhost/127.0.0.1) to the keycloak container so
#   OIDC discovery returns browser-reachable URLs and matches host-issued JWT issuers.
# - Runs mlflow db upgrade and seeds Hermes service accounts into auth.db.
# - Starts MLflow tracking server with Keycloak OIDC auth on port 9005.
set -euo pipefail

: "${MLFLOW_KEYCLOAK_URL:?MLFLOW_KEYCLOAK_URL is required in .env}"
: "${MLFLOW_KEYCLOAK_REALM:?MLFLOW_KEYCLOAK_REALM is required in .env}"
: "${MLFLOW_OIDC_CLIENT_ID:?MLFLOW_OIDC_CLIENT_ID is required in .env}"
: "${MLFLOW_OIDC_CLIENT_SECRET:?MLFLOW_OIDC_CLIENT_SECRET is required in .env}"
: "${MLFLOW_SECRET_KEY:?MLFLOW_SECRET_KEY is required in .env}"

DATA_DIR="/data"
MLFLOW_RUNS_DIR="${DATA_DIR}/mlruns"
MLFLOW_DB="${DATA_DIR}/mlflow.db"
AUTH_DB="${DATA_DIR}/auth.db"
PORT="9005"

mkdir -p "${MLFLOW_RUNS_DIR}"

# If MLFLOW_KEYCLOAK_URL points to localhost/127.0.0.1:<port>, forward loopback:<port> -> keycloak:<port>
# so Keycloak receives the exact Host header and returns matching issuer/browser URLs.
KC_HOST_PORT="$(python3 - "${MLFLOW_KEYCLOAK_URL}" <<'PY'
import sys
from urllib.parse import urlparse
u = urlparse(sys.argv[1])
if u.hostname in ("localhost", "127.0.0.1"):
    print(u.port or (443 if u.scheme == "https" else 80))
PY
)"

if [ -n "${KC_HOST_PORT}" ]; then
  KC_UPSTREAM_HOST="${MLFLOW_KEYCLOAK_UPSTREAM_HOST:-keycloak}"
  echo "[mlflow] Forwarding 127.0.0.1:${KC_HOST_PORT} -> ${KC_UPSTREAM_HOST}:${KC_HOST_PORT}"
  python3 - "${KC_HOST_PORT}" "${KC_UPSTREAM_HOST}" <<'PY' &
import asyncio, sys

port = int(sys.argv[1])
upstream = sys.argv[2]

async def pipe(reader, writer):
    try:
        while data := await reader.read(65536):
            writer.write(data)
            await writer.drain()
    except Exception:
        pass
    finally:
        writer.close()

async def handle(client_r, client_w):
    try:
        up_r, up_w = await asyncio.open_connection(upstream, port)
    except Exception:
        client_w.close()
        return
    await asyncio.gather(pipe(client_r, up_w), pipe(up_r, client_w))

async def main():
    servers = []
    for host in ("127.0.0.1", "::1"):
        try:
            servers.append(await asyncio.start_server(handle, host, port))
        except OSError:
            pass
    if not servers:
        raise RuntimeError(f"Failed to bind loopback forwarder on port {port}")
    await asyncio.gather(*(s.serve_forever() for s in servers))

asyncio.run(main())
PY
  python3 - "${KC_HOST_PORT}" <<'PY'
import socket, sys, time
port = int(sys.argv[1])
for _ in range(30):
    try:
        with socket.create_connection(("127.0.0.1", port), timeout=0.2):
            sys.exit(0)
    except OSError:
        time.sleep(0.1)
sys.exit("ERROR: Loopback Keycloak forwarder did not become ready")
PY
fi

OIDC_REALM_URL="${MLFLOW_KEYCLOAK_URL%/}/realms/${MLFLOW_KEYCLOAK_REALM}/.well-known/openid-configuration"

echo "[mlflow] Waiting for Keycloak OIDC discovery at ${OIDC_REALM_URL}..."
for i in $(seq 1 30); do
  if curl -fsS --connect-timeout 2 --max-time 5 "${OIDC_REALM_URL}" >/dev/null 2>&1; then
    echo "[mlflow] Keycloak OIDC is reachable."
    break
  fi
  if [ "$i" -eq 30 ]; then
    echo "[mlflow] ERROR: Keycloak is not reachable at ${OIDC_REALM_URL}." >&2
    exit 1
  fi
  sleep 1
done

export OIDC_DISCOVERY_URL="${OIDC_REALM_URL}"
export OIDC_CLIENT_ID="${MLFLOW_OIDC_CLIENT_ID}"
export OIDC_CLIENT_SECRET="${MLFLOW_OIDC_CLIENT_SECRET}"
export OIDC_REDIRECT_URI="${MLFLOW_OIDC_REDIRECT_URI:-http://localhost:${PORT}/callback}"
export OIDC_SCOPE="openid profile email"
export SECRET_KEY="${MLFLOW_SECRET_KEY}"
export OIDC_USERS_DB_URI="sqlite:///${AUTH_DB}"
export OIDC_ADMIN_GROUP_NAME="admin"
export OIDC_GROUP_NAME="authenticated,admin"
export OIDC_GROUP_NAME_PATTERN="*"

echo "[mlflow] Running MLflow DB schema upgrade..."
mlflow db upgrade "sqlite:///${MLFLOW_DB}"

echo "[mlflow] Seeding Hermes service accounts into auth.db..."
python3 - <<'PY'
from mlflow_oidc_auth.store import store
from mlflow_oidc_auth import user as user_module

store.populate_groups(["authenticated", "admin"])
for username, display_name in (
    ("service-account-service-mlflow", "Service Account MLflow"),
    ("service-account-service-ai-studio", "Service Account AI Studio"),
    ("service-account-cms-service", "Service Account CMS Service"),
):
    try:
        user_module.create_user(
            username=username,
            display_name=display_name,
            is_admin=True,
            is_service_account=True,
        )
    except Exception as exc:
        if "already exists" not in str(exc).lower():
            raise
    user_module.update_user(username=username, group_names=["authenticated", "admin"])
print("[mlflow] Service accounts ready.")
PY

echo "[mlflow] Starting MLflow server with Keycloak OIDC on port ${PORT} (workers=${MLFLOW_WORKERS:-1})..."
exec mlflow server \
  --app-name oidc-auth \
  --host 0.0.0.0 \
  --port "${PORT}" \
  --workers "${MLFLOW_WORKERS:-1}" \
  --backend-store-uri "sqlite:///${MLFLOW_DB}" \
  --default-artifact-root "file://${MLFLOW_RUNS_DIR}" \
  --allowed-hosts '*'
