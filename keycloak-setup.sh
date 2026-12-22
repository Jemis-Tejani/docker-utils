#!/usr/bin/env bash
# keycloak-setup.sh
# Set up Keycloak realm, clients, roles, and components locally via curl REST APIs.
# Synced with one-click-application/services/keycloak-setup.sh (plus local MLflow groups mapper).

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
die() { echo "❌ Error: $*" >&2; exit 1; }
for cmd in curl jq; do
  command -v "$cmd" >/dev/null 2>&1 || die "'$cmd' is required but not found in PATH."
done

# shellcheck source=scripts/load-env.sh
source "${SCRIPT_DIR}/scripts/load-env.sh"
load_env "${SCRIPT_DIR}/.env"

echo "---------- LOCAL KEYCLOAK SCRIPT EXECUTION ----------"

# Configuration variables (CLI env overrides > .env > local defaults)
REALM_NAME=${REALM_NAME:-"default_gmail_5"}
DOMAIN=${DOMAIN:-"localhost"}
SSL_ENABLED=${SSL_ENABLED:-"false"}
ADMIN_USER=${ADMIN_USER:-${KEYCLOAK_ADMIN:-"admin"}}
ADMIN_PASSWORD=${ADMIN_PASSWORD:-${KEYCLOAK_ADMIN_PASSWORD:-"admin"}}
STRAPI_BASE_URL=${STRAPI_BASE_URL:-"http://host.docker.internal:1337"}

CURL_TIMEOUT_ARGS=(--connect-timeout 5 --max-time 30)

# Auto-detect Keycloak URL
KEYCLOAK_URL=""
TOKEN=""
for possible_url in "http://localhost:8090/keycloak" "http://localhost:8090" "http://localhost:8080/keycloak" "http://localhost:8080"; do
  echo "Checking connection to Keycloak at ${possible_url}..."
  TEST_TOKEN=$(curl -sS "${CURL_TIMEOUT_ARGS[@]}" --fail -X POST "${possible_url}/realms/master/protocol/openid-connect/token" \
    -H "Content-Type: application/x-www-form-urlencoded" \
    --data-urlencode "username=${ADMIN_USER}" \
    --data-urlencode "password=${ADMIN_PASSWORD}" \
    -d "grant_type=password" \
    -d "client_id=admin-cli" 2>/dev/null | jq -r '.access_token // empty' 2>/dev/null) || true

  if [ -n "$TEST_TOKEN" ]; then
    KEYCLOAK_URL="${possible_url}"
    TOKEN="${TEST_TOKEN}"
    echo "✅ Successfully authenticated with admin credentials at ${KEYCLOAK_URL}!"
    break
  fi
done

if [ -z "$KEYCLOAK_URL" ]; then
  echo "❌ Error: Could not authenticate with Keycloak on port 8090 or 8080 (tried path prefixes /keycloak and /)."
  echo "Please check that Keycloak is running and admin credentials are correct (User: $ADMIN_USER)."
  exit 1
fi

# REST API Helper Functions
kc_api() {
  local method="$1" path="$2" data="${3:-}"
  local tmp_body http_code curl_rc=0
  tmp_body="$(mktemp)"
  if [ -n "$data" ]; then
    http_code=$(curl -sS "${CURL_TIMEOUT_ARGS[@]}" -o "$tmp_body" -w '%{http_code}' \
      -X "$method" "${KEYCLOAK_URL}${path}" \
      -H "Authorization: Bearer $TOKEN" \
      -H "Content-Type: application/json" \
      --data-binary "$data") || curl_rc=$?
  else
    http_code=$(curl -sS "${CURL_TIMEOUT_ARGS[@]}" -o "$tmp_body" -w '%{http_code}' \
      -X "$method" "${KEYCLOAK_URL}${path}" \
      -H "Authorization: Bearer $TOKEN") || curl_rc=$?
  fi
  if [ "$curl_rc" -ne 0 ]; then
    rm -f "$tmp_body"
    die "Keycloak API ${method} ${path} failed (curl exit ${curl_rc})"
  fi
  if [[ "$http_code" -lt 200 || "$http_code" -ge 300 ]]; then
    local err_body; err_body="$(cat "$tmp_body")"; rm -f "$tmp_body"
    die "Keycloak API ${method} ${path} failed with HTTP ${http_code}: ${err_body}"
  fi
  cat "$tmp_body"
  rm -f "$tmp_body"
}

get_client_uuid() {
  local cid=$1
  curl -sSf "${CURL_TIMEOUT_ARGS[@]}" -G -H "Authorization: Bearer $TOKEN" \
    --data-urlencode "clientId=${cid}" \
    "${KEYCLOAK_URL}/admin/realms/${REALM_NAME}/clients" \
    | jq -r --arg cid "$cid" '[.[] | select(.clientId == $cid)][0].id // empty'
}

get_user_uuid() {
  local username=$1
  curl -sSf "${CURL_TIMEOUT_ARGS[@]}" -G -H "Authorization: Bearer $TOKEN" \
    --data-urlencode "username=${username}" \
    --data-urlencode "exact=true" \
    "${KEYCLOAK_URL}/admin/realms/${REALM_NAME}/users" \
    | jq -r --arg u "$username" '[.[] | select(.username == $u)][0].id // empty'
}

get_role_info() {
  local role_name=$1
  kc_api GET "/admin/realms/${REALM_NAME}/roles/${role_name}"
}

get_client_secret() {
  local client_uuid=$1
  curl -sS "${CURL_TIMEOUT_ARGS[@]}" -H "Authorization: Bearer $TOKEN" \
    "${KEYCLOAK_URL}/admin/realms/${REALM_NAME}/clients/${client_uuid}/client-secret" \
    | jq -r '.value // empty' 2>/dev/null || true
}

create_or_update_client() {
  local client_id=$1
  local payload=$2

  local client_uuid
  client_uuid=$(get_client_uuid "$client_id")
  if [ -n "$client_uuid" ]; then
    echo "⚙️ Client '$client_id' already exists. Updating configuration..."
    kc_api PUT "/admin/realms/${REALM_NAME}/clients/${client_uuid}" "$payload" > /dev/null
  else
    echo "⚙️ Creating client '$client_id'..."
    kc_api POST "/admin/realms/${REALM_NAME}/clients" "$payload" > /dev/null
  fi
}

assign_role_to_service_account() {
  local client=$1
  local role_name=$2

  local username="service-account-${client}"
  local user_uuid
  user_uuid=$(get_user_uuid "$username")

  # Retry a couple of times as Keycloak asynchronously creates service accounts
  if [ -z "$user_uuid" ]; then
    sleep 1
    user_uuid=$(get_user_uuid "$username")
  fi

  if [ -n "$user_uuid" ]; then
    local role_info role_uuid role_payload
    role_info=$(get_role_info "$role_name")
    role_uuid=$(printf '%s' "$role_info" | jq -r '.id // empty')

    if [ -n "$role_uuid" ]; then
      echo "🔑 Assigning '$role_name' role to service account of client '$client'..."
      role_payload=$(jq -nc --arg id "$role_uuid" --arg name "$role_name" '[{id: $id, name: $name}]')
      kc_api POST "/admin/realms/${REALM_NAME}/users/${user_uuid}/role-mappings/realm" "$role_payload" > /dev/null
    else
      echo "⚠️ Could not find role ID for role: $role_name" >&2
    fi
  else
    echo "⚠️ Could not find user UUID for service account username: $username" >&2
  fi
}

assign_client_role_to_user() {
  local target_username=$1
  local client_id=$2
  local role_name=$3

  local user_uuid client_uuid
  user_uuid=$(get_user_uuid "$target_username")
  client_uuid=$(get_client_uuid "$client_id")

  if [ -n "$user_uuid" ] && [ -n "$client_uuid" ]; then
    local role_info role_uuid role_payload
    role_info=$(kc_api GET "/admin/realms/${REALM_NAME}/clients/${client_uuid}/roles/${role_name}")
    role_uuid=$(printf '%s' "$role_info" | jq -r '.id // empty')

    if [ -n "$role_uuid" ]; then
      echo "👑 Assigning client role '$role_name' from client '$client_id' to user '$target_username'..."
      role_payload=$(jq -nc --arg id "$role_uuid" --arg name "$role_name" '[{id: $id, name: $name}]')
      kc_api POST "/admin/realms/${REALM_NAME}/users/${user_uuid}/role-mappings/clients/${client_uuid}" "$role_payload" > /dev/null
    else
      echo "⚠️ Could not find role ID for client role: $role_name" >&2
    fi
  else
    echo "⚠️ Could not find user UUID ($target_username) or client UUID ($client_id)" >&2
  fi
}

add_protocol_mapper() {
  local client_id=$1
  local mapper_name=$2
  local mapper_type=$3
  local config_json=$4

  local client_uuid
  client_uuid=$(get_client_uuid "$client_id")
  if [ -z "$client_uuid" ]; then
    echo "⚠️ Could not find client UUID for: $client_id" >&2
    return 1
  fi

  # Check if mapper already exists (exact name match via jq — preserves spaces in mapper names)
  local existing_id payload
  existing_id=$(kc_api GET "/admin/realms/${REALM_NAME}/clients/${client_uuid}/protocol-mappers/models" \
    | jq -r --arg name "$mapper_name" '[.[] | select(.name == $name)][0].id // empty')

  if [ -n "$existing_id" ]; then
    echo "ℹ️ Protocol mapper '$mapper_name' already exists for '$client_id'. Updating..."
    payload=$(jq -nc --arg id "$existing_id" --arg name "$mapper_name" --arg type "$mapper_type" --argjson config "$config_json" \
      '{id: $id, name: $name, protocol: "openid-connect", protocolMapper: $type, config: $config}')
    kc_api PUT "/admin/realms/${REALM_NAME}/clients/${client_uuid}/protocol-mappers/models/${existing_id}" "$payload" > /dev/null
  else
    echo "🔌 Adding protocol mapper '$mapper_name' to '$client_id'..."
    payload=$(jq -nc --arg name "$mapper_name" --arg type "$mapper_type" --argjson config "$config_json" \
      '{name: $name, protocol: "openid-connect", protocolMapper: $type, config: $config}')
    kc_api POST "/admin/realms/${REALM_NAME}/clients/${client_uuid}/protocol-mappers/models" "$payload" > /dev/null
  fi
}

# --- 0.5. Master Realm Admin Console Configuration & SSL ---
echo "⚙️ Configuring master realm SSL & security-admin-console origins..."
if [ "$SSL_ENABLED" = "true" ]; then
  REALM_SSL_PARAM="EXTERNAL"
  echo "🔒 Setting master realm sslRequired=EXTERNAL (SSL Enabled)"
else
  REALM_SSL_PARAM="NONE"
  echo "🌐 Setting master realm sslRequired=NONE (SSL Disabled / Non-SSL Mode)"
fi
kc_api PUT "/admin/realms/master" "{\"sslRequired\":\"${REALM_SSL_PARAM}\"}" > /dev/null

CONSOLE_CLIENT_UUID=$(curl -sSf "${CURL_TIMEOUT_ARGS[@]}" -G -H "Authorization: Bearer $TOKEN" \
  --data-urlencode "clientId=security-admin-console" \
  "${KEYCLOAK_URL}/admin/realms/master/clients" \
  | jq -r '[.[] | select(.clientId == "security-admin-console")][0].id // empty')
if [ -n "$CONSOLE_CLIENT_UUID" ]; then
  if [ "$SSL_ENABLED" = "true" ] && [ -n "$DOMAIN" ]; then
    CONSOLE_PAYLOAD="{\"redirectUris\":[\"/admin/master/console/*\",\"https://${DOMAIN}/keycloak/admin/master/console/*\"],\"webOrigins\":[\"+\",\"https://${DOMAIN}\"]}"
  elif [ -n "$DOMAIN" ]; then
    CONSOLE_PAYLOAD="{\"redirectUris\":[\"/admin/master/console/*\",\"https://${DOMAIN}/keycloak/admin/master/console/*\",\"http://${DOMAIN}/keycloak/admin/master/console/*\",\"*\"],\"webOrigins\":[\"+\",\"*\",\"https://${DOMAIN}\",\"http://${DOMAIN}\"]}"
  else
    CONSOLE_PAYLOAD="{\"redirectUris\":[\"/admin/master/console/*\",\"*\"],\"webOrigins\":[\"+\",\"*\"]}"
  fi
  kc_api PUT "/admin/realms/master/clients/${CONSOLE_CLIENT_UUID}" "$CONSOLE_PAYLOAD" > /dev/null
fi

# --- 1. Realm Management & Security Policy ---
echo "[1/4] Creating or updating Realm '$REALM_NAME'..."
REALM_STATUS=$(curl -sS "${CURL_TIMEOUT_ARGS[@]}" -o /dev/null -w "%{http_code}" -H "Authorization: Bearer $TOKEN" "${KEYCLOAK_URL}/admin/realms/${REALM_NAME}")

# Realm session/token/security policy:
#   accessTokenLifespan=900          API access token (JWT) validity: 15m.
#   ssoSessionIdleTimeout=86400      24h idle timeout for local dev convenience.
#   ssoSessionMaxLifespan=86400      24h hard cap.
#   clientSessionIdleTimeout=86400   Refresh-token idle window.
#   clientSessionMaxLifespan=86400   Refresh-token hard cap.
#   accessCodeLifespanLogin=1800     30m max age of a rendered login form.
#   accessCodeLifespanUserAction=900 15m max age of in-session action pages.
#   bruteForceProtected=true         Lock account temporarily after repeated bad passwords.
#   permanentLockout=false           Lockouts self-heal — no admin unlock needed.
#   failureFactor=10                 10 failures before lockout kicks in.
#   waitIncrementSeconds=60          Each further failure adds 60s.
#   maxFailureWaitSeconds=900        Max lockout 15m.
#   quickLoginCheckMilliSeconds=1000 2 attempts within 1s considered rapid-fire script.
#   minimumQuickLoginWaitSeconds=60  Draws 60s wait.
#   maxDeltaTimeSeconds=43200        Failure counter resets after 12h.
REALM_POLICY_JSON="\"sslRequired\":\"${REALM_SSL_PARAM}\",\"editUsernameAllowed\":true,\"resetPasswordAllowed\":true,\"accessTokenLifespan\":900,\"ssoSessionIdleTimeout\":86400,\"ssoSessionMaxLifespan\":86400,\"clientSessionIdleTimeout\":86400,\"clientSessionMaxLifespan\":86400,\"accessCodeLifespanLogin\":1800,\"accessCodeLifespanUserAction\":900,\"bruteForceProtected\":true,\"permanentLockout\":false,\"failureFactor\":10,\"waitIncrementSeconds\":60,\"maxFailureWaitSeconds\":900,\"quickLoginCheckMilliSeconds\":1000,\"minimumQuickLoginWaitSeconds\":60,\"maxDeltaTimeSeconds\":43200"

if [ "$REALM_STATUS" = "200" ]; then
  echo "Realm '$REALM_NAME' already exists. Updating settings..."
  kc_api PUT "/admin/realms/${REALM_NAME}" "{${REALM_POLICY_JSON}}" > /dev/null
else
  echo "Creating Realm '$REALM_NAME'..."
  kc_api POST "/admin/realms" "{\"realm\":\"${REALM_NAME}\",\"enabled\":true,${REALM_POLICY_JSON}}" > /dev/null
fi

# --- 2. Roles Setup ---
echo "[2/4] Creating Realm Roles in '$REALM_NAME'..."
ROLES=("admin" "microservice" "user" "authenticated" "guest_access")
for role in "${ROLES[@]}"; do
  ROLE_STATUS=$(curl -sS "${CURL_TIMEOUT_ARGS[@]}" -o /dev/null -w "%{http_code}" -H "Authorization: Bearer $TOKEN" "${KEYCLOAK_URL}/admin/realms/${REALM_NAME}/roles/${role}")
  if [ "$ROLE_STATUS" = "200" ]; then
    echo "Role '$role' already exists"
  else
    kc_api POST "/admin/realms/${REALM_NAME}/roles" "{\"name\":\"${role}\"}" > /dev/null
    echo "Role '$role' created"
  fi
done

# --- 3. Clients Generation ---
echo "[3/4] Generating Service Clients in '$REALM_NAME' realm..."
CLIENTS=(
  "service-sql-gateway"
  "service-data-sync"
  "service-flow-service"
  "service-system-details"
  "service-ai-studio"
  "service-jupyter"
  "service-openmetadata"
  "license"
  "frontend"
  "service-mlflow"
  "service-gravitino"
  "service-duckdb"
  "service-opa-bundle"
  "service-openobserve"
)

for client in "${CLIENTS[@]}"; do
  if [ "$client" == "frontend" ]; then
    echo "🌐 Configuring Frontend Client..."
    if [ "$SSL_ENABLED" = "true" ] && [ -n "$DOMAIN" ]; then
      FRONTEND_REDIRECT_URIS="[\"https://${DOMAIN}/*\"]"
      FRONTEND_WEB_ORIGINS="[\"https://${DOMAIN}\"]"
    elif [ -n "$DOMAIN" ]; then
      FRONTEND_REDIRECT_URIS="[\"https://${DOMAIN}/*\",\"http://${DOMAIN}/*\",\"*\"]"
      FRONTEND_WEB_ORIGINS="[\"+\",\"*\",\"https://${DOMAIN}\",\"http://${DOMAIN}\"]"
    else
      FRONTEND_REDIRECT_URIS='["*"]'
      FRONTEND_WEB_ORIGINS='["+","*"]'
    fi
    PAYLOAD=$(cat <<EOF
{
  "clientId": "frontend",
  "enabled": true,
  "publicClient": true,
  "standardFlowEnabled": true,
  "directAccessGrantsEnabled": false,
  "serviceAccountsEnabled": false,
  "redirectUris": ${FRONTEND_REDIRECT_URIS},
  "webOrigins": ${FRONTEND_WEB_ORIGINS},
  "attributes": {
    "pkce.code.challenge.method": "S256",
    "use.refresh.tokens": "true",
    "post.logout.redirect.uris": "*"
  }
}
EOF
)
    create_or_update_client "frontend" "$PAYLOAD"

    # Configure Audience Mapper for service-jupyter in frontend client
    add_protocol_mapper "frontend" "service-jupyter-audience" "oidc-audience-mapper" '{
      "included.client.audience": "service-jupyter",
      "id.token.claim": "false",
      "access.token.claim": "true",
      "introspection.token.claim": "true"
    }'

  elif [ "$client" == "service-mlflow" ]; then
    echo "⚙️ Configuring MLflow Service Client..."
    PAYLOAD=$(cat <<EOF
{
  "clientId": "service-mlflow",
  "enabled": true,
  "publicClient": false,
  "clientAuthenticatorType": "client-secret",
  "serviceAccountsEnabled": true,
  "standardFlowEnabled": true,
  "implicitFlowEnabled": true,
  "directAccessGrantsEnabled": true,
  "authorizationServicesEnabled": true,
  "redirectUris": ["*"],
  "webOrigins": ["*"],
  "attributes": {
    "access.token.lifespan": "31536000",
    "post.logout.redirect.uris": "*"
  }
}
EOF
)
    create_or_update_client "service-mlflow" "$PAYLOAD"
    assign_role_to_service_account "service-mlflow" "microservice"

    # Add realm roles to groups mapper for MLflow OIDC auth
    add_protocol_mapper "service-mlflow" "realm roles to groups" "oidc-usermodel-realm-role-mapper" '{
      "claim.name": "groups",
      "jsonType.label": "String",
      "id.token.claim": "true",
      "access.token.claim": "true",
      "userinfo.token.claim": "true",
      "introspection.token.claim": "true",
      "multivalued": "true"
    }'

  elif [ "$client" == "service-gravitino" ]; then
    echo "⚙️ Configuring Gravitino Service Client..."
    PAYLOAD=$(cat <<EOF
{
  "clientId": "service-gravitino",
  "enabled": true,
  "publicClient": false,
  "clientAuthenticatorType": "client-secret",
  "serviceAccountsEnabled": true,
  "standardFlowEnabled": true,
  "implicitFlowEnabled": false,
  "directAccessGrantsEnabled": true,
  "redirectUris": ["/*"],
  "webOrigins": ["*"],
  "attributes": {
    "access.token.lifespan": "31536000"
  }
}
EOF
)
    create_or_update_client "service-gravitino" "$PAYLOAD"
    assign_role_to_service_account "service-gravitino" "microservice"

    # Add audience mapper for service-gravitino
    add_protocol_mapper "service-gravitino" "gravitino-audience" "oidc-audience-mapper" '{
      "included.client.audience": "service-gravitino",
      "id.token.claim": "false",
      "access.token.claim": "true",
      "introspection.token.claim": "true"
    }'

  elif [ "$client" == "service-duckdb" ]; then
    echo "⚙️ Configuring DuckDB Federation Service Client..."
    PAYLOAD=$(cat <<EOF
{
  "clientId": "service-duckdb",
  "enabled": true,
  "publicClient": false,
  "clientAuthenticatorType": "client-secret",
  "serviceAccountsEnabled": true,
  "standardFlowEnabled": true,
  "implicitFlowEnabled": false,
  "directAccessGrantsEnabled": true,
  "redirectUris": ["/*"],
  "webOrigins": ["*"],
  "attributes": {
    "access.token.lifespan": "31536000"
  }
}
EOF
)
    create_or_update_client "service-duckdb" "$PAYLOAD"
    assign_role_to_service_account "service-duckdb" "microservice"

    # Add audience mapper for service-duckdb
    add_protocol_mapper "service-duckdb" "duckdb-audience" "oidc-audience-mapper" '{
      "included.client.audience": "service-duckdb",
      "id.token.claim": "false",
      "access.token.claim": "true",
      "introspection.token.claim": "true"
    }'

  else
    echo "⚙️ Configuring Service Client: $client ..."
    IMPLICIT_FLOW="false"
    STANDARD_FLOW="false"
    REDIRECT_URIS="[]"
    WEB_ORIGINS="[]"
    if [ "$client" == "service-openmetadata" ]; then
      IMPLICIT_FLOW="true"
      STANDARD_FLOW="true"
      REDIRECT_URIS='["*"]'
      WEB_ORIGINS='["*"]'
    elif [ "$client" == "service-openobserve" ]; then
      IMPLICIT_FLOW="false"
      STANDARD_FLOW="true"
      REDIRECT_URIS='["*"]'
      WEB_ORIGINS='["*"]'
    fi

    PAYLOAD=$(cat <<EOF
{
  "clientId": "${client}",
  "enabled": true,
  "publicClient": false,
  "clientAuthenticatorType": "client-secret",
  "serviceAccountsEnabled": true,
  "standardFlowEnabled": ${STANDARD_FLOW},
  "implicitFlowEnabled": ${IMPLICIT_FLOW},
  "directAccessGrantsEnabled": false,
  "redirectUris": ${REDIRECT_URIS},
  "webOrigins": ${WEB_ORIGINS},
  "attributes": {
    "access.token.lifespan": "31536000"
  }
}
EOF
)
    create_or_update_client "$client" "$PAYLOAD"
    assign_role_to_service_account "$client" "microservice"

    if [ "$client" == "service-openobserve" ]; then
      echo "🔑 Configuring Audience Mapper for service-openobserve..."
      add_protocol_mapper "service-openobserve" "service-openobserve-audience" "oidc-audience-mapper" '{
        "included.client.audience": "service-openobserve",
        "id.token.claim": "false",
        "access.token.claim": "true",
        "introspection.token.claim": "true"
      }'
    fi

    if [ "$client" == "service-ai-studio" ]; then
      echo "🔑 Adding hardcoded 'email' claim mapper to $client (for MLflow service auth)..."
      add_protocol_mapper "$client" "mlflow-service-email" "oidc-hardcoded-claim-mapper" '{
        "claim.name": "email",
        "claim.value": "ml-service@iidrak.internal",
        "jsonType.label": "String",
        "id.token.claim": "true",
        "access.token.claim": "true",
        "introspection.token.claim": "true",
        "userinfo.token.claim": "true"
      }'
    fi
  fi
done

# --- 4. Extra Client Configurations (Theme, cms-service, cms-mlflow-service, IsAdminRoleMapper, User Storage) ---
echo "[4/4] Finalizing theme and custom client mappings..."

echo "🎨 Updating Login Theme of '$REALM_NAME' realm to 'nexaris'..."
kc_api PUT "/admin/realms/${REALM_NAME}" '{"loginTheme":"nexaris"}' > /dev/null

echo "📦 Ensuring 'cms-service' exists in '$REALM_NAME' realm with Service Account Roles..."
CMS_PAYLOAD=$(cat <<EOF
{
  "clientId": "cms-service",
  "enabled": true,
  "clientAuthenticatorType": "client-secret",
  "serviceAccountsEnabled": true,
  "publicClient": false,
  "authorizationServicesEnabled": true,
  "directAccessGrantsEnabled": true,
  "redirectUris": ["*"],
  "webOrigins": ["*"],
  "adminUrl": "*",
  "attributes": {
    "access.token.lifespan": "86400"
  }
}
EOF
)
create_or_update_client "cms-service" "$CMS_PAYLOAD"

echo "👑 Assigning management roles to 'cms-service' service account..."
CMS_ROLES=("view-identity-providers" "manage-identity-providers" "manage-users" "query-users" "view-users" "manage-realm" "impersonation")
for role in "${CMS_ROLES[@]}"; do
  assign_client_role_to_user "service-account-cms-service" "realm-management" "$role"
done

echo "🔑 Configuring Audience Mapper for service-jupyter in cms-service client..."
add_protocol_mapper "cms-service" "service-jupyter-audience" "oidc-audience-mapper" '{
  "included.client.audience": "service-jupyter",
  "id.token.claim": "false",
  "access.token.claim": "true",
  "introspection.token.claim": "true"
}'

# OpenMetadata 2.1+ rejects a Keycloak token unless its audience includes OpenMetadata's own
# client (service-openmetadata); the services it trusts as admins call its API with their
# service-account tokens, and the CMS calls it on a user's behalf with that user's token
# (issued to the frontend client), so all of these tokens must name it too.
echo "🔑 Configuring service-openmetadata audience on the clients that call OpenMetadata..."
for om_caller in "frontend" "cms-service" "service-sql-gateway" "service-data-sync"; do
  add_protocol_mapper "$om_caller" "service-openmetadata-audience" "oidc-audience-mapper" '{
    "included.client.audience": "service-openmetadata",
    "id.token.claim": "false",
    "access.token.claim": "true",
    "introspection.token.claim": "true"
  }'
done

# OpenMetadata 2.1+ also refuses a token that says email_verified=false. Service accounts have no
# email, yet the built-in "email" client scope still adds email_verified=false to their tokens, so
# it is removed from the service clients. User tokens (frontend) keep it.
EMAIL_SCOPE_ID=$(kc_api GET "/admin/realms/${REALM_NAME}/client-scopes" \
  | jq -r '[.[] | select(.name == "email")][0].id // empty')
for om_service in "cms-service" "service-sql-gateway" "service-data-sync"; do
  OM_SERVICE_UUID=$(get_client_uuid "$om_service")
  if [ -n "$OM_SERVICE_UUID" ] && [ -n "$EMAIL_SCOPE_ID" ]; then
    del_code=$(curl -sS "${CURL_TIMEOUT_ARGS[@]}" -o /dev/null -w "%{http_code}" -X DELETE -H "Authorization: Bearer $TOKEN" \
      "${KEYCLOAK_URL}/admin/realms/${REALM_NAME}/clients/${OM_SERVICE_UUID}/default-client-scopes/${EMAIL_SCOPE_ID}")
    if [[ "$del_code" -ne 204 && "$del_code" -ne 200 && "$del_code" -ne 404 ]]; then
      die "Failed to remove email scope from ${om_service} (HTTP ${del_code})"
    fi
  fi
done

echo "🔌 Adding IsAdminRoleMapper custom mapper to 'frontend', 'service-openmetadata', and 'cms-service' clients..."
for target_client in "frontend" "service-openmetadata" "cms-service"; do
  add_protocol_mapper "$target_client" "Is Admin Mapper" "oidc-is-admin-role-mapper" '{
    "id.token.claim": "true",
    "access.token.claim": "true",
    "userinfo.token.claim": "true",
    "default.role": "DataConsumer"
  }'
done

echo "📦 Ensuring 'cms-mlflow-service' exists in '$REALM_NAME' realm..."
CMS_MLFLOW_PAYLOAD=$(cat <<EOF
{
  "clientId": "cms-mlflow-service",
  "enabled": true,
  "clientAuthenticatorType": "client-secret",
  "serviceAccountsEnabled": true,
  "publicClient": false,
  "standardFlowEnabled": false,
  "implicitFlowEnabled": false,
  "directAccessGrantsEnabled": false,
  "attributes": {
    "access.token.lifespan": "31536000"
  }
}
EOF
)
create_or_update_client "cms-mlflow-service" "$CMS_MLFLOW_PAYLOAD"
assign_role_to_service_account "cms-mlflow-service" "microservice"

echo "🔑 Adding hardcoded 'email' claim mapper to cms-mlflow-service (for MLflow service auth)..."
add_protocol_mapper "cms-mlflow-service" "mlflow-service-email" "oidc-hardcoded-claim-mapper" '{
  "claim.name": "email",
  "claim.value": "ml-service@iidrak.internal",
  "jsonType.label": "String",
  "id.token.claim": "true",
  "access.token.claim": "true",
  "introspection.token.claim": "true",
  "userinfo.token.claim": "true"
}'

# Deep Research (DeerFlow): its own client-credentials client, like MLflow's callers. AI Studio accepts only this
# client's tokens on DeerFlow's callbacks; DeerFlow accepts service-ai-studio's. No microservice role: DeerFlow never
# calls the CMS. The CMS passes the secret to the Deep Research release (App Config KC_SVC_DEERFLOW_CLIENT_SECRET).
echo "📦 Ensuring 'service-deer-flow' exists in '$REALM_NAME' realm..."
DEERFLOW_PAYLOAD=$(cat <<EOF
{
  "clientId": "service-deer-flow",
  "enabled": true,
  "clientAuthenticatorType": "client-secret",
  "serviceAccountsEnabled": true,
  "publicClient": false,
  "standardFlowEnabled": false,
  "implicitFlowEnabled": false,
  "directAccessGrantsEnabled": false
}
EOF
)
create_or_update_client "service-deer-flow" "$DEERFLOW_PAYLOAD"

echo "🔌 Registering Strapi User Storage Provider component..."
REALM_ID=$(kc_api GET "/admin/realms/${REALM_NAME}" | jq -r '.id // empty')
REALM_ID=${REALM_ID:-$REALM_NAME}

EXISTING_COMP=$(curl -sSf "${CURL_TIMEOUT_ARGS[@]}" -G -H "Authorization: Bearer $TOKEN" \
  --data-urlencode "name=Strapi Backend" \
  "${KEYCLOAK_URL}/admin/realms/${REALM_NAME}/components" \
  | jq -r '[.[] | select(.name == "Strapi Backend" and .providerId == "strapi-user-provider")][0].id // empty')

STRAPI_COMP_PAYLOAD=$(jq -nc --arg parentId "$REALM_ID" --arg baseUrl "$STRAPI_BASE_URL" '{
  name: "Strapi Backend",
  providerId: "strapi-user-provider",
  providerType: "org.keycloak.storage.UserStorageProvider",
  parentId: $parentId,
  config: {
    strapiBaseUrl: [$baseUrl],
    strapiAuthPath: ["/api/auth/local"],
    authParamValue: ["strapi"],
    priority: ["0"]
  }
}')

if [ -z "$EXISTING_COMP" ]; then
  kc_api POST "/admin/realms/${REALM_NAME}/components" "$STRAPI_COMP_PAYLOAD" > /dev/null
  echo "✅ Strapi User Storage Provider registered successfully."
else
  STRAPI_COMP_UPDATE=$(jq -nc --arg id "$EXISTING_COMP" --argjson body "$STRAPI_COMP_PAYLOAD" '$body + {id: $id}')
  kc_api PUT "/admin/realms/${REALM_NAME}/components/${EXISTING_COMP}" "$STRAPI_COMP_UPDATE" > /dev/null
  echo "✅ Strapi User Storage Provider updated successfully."
fi

# Print out all generated secrets as summary
echo ""
echo "================ KEYCLOAK CLIENT SECRETS ================"
for client in "${CLIENTS[@]}" "cms-service" "cms-mlflow-service" "service-deer-flow"; do
  CLIENT_UUID=$(get_client_uuid "$client")
  if [ -n "$CLIENT_UUID" ]; then
    SECRET=$(get_client_secret "$CLIENT_UUID")
    if [ -n "$SECRET" ]; then
      echo "✅ Client: $client | Secret: $SECRET"
    else
      echo "✅ Client: $client | (No client secret/public client)"
    fi
  else
    echo "⚠️ Client: $client | (Could not find client)"
  fi
done
echo "========================================================="
echo ""
echo "✅ KEYCLOAK SETUP COMPLETED SUCCESSFULLY"
echo "---------------------------------------------------------"
