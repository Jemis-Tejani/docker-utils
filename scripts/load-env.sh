# Shared helper to load and validate variables from docker-utils/.env
# without executing it, leaking unrelated compose vars, or overwriting CLI overrides.
#
# Usage:
#   source "${SCRIPT_DIR}/scripts/load-env.sh"
#   load_env "${SCRIPT_DIR}/.env"
#   require_env HERMES_ROOT

load_env() {
  local env_file="$1" line key val
  [ -f "$env_file" ] || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    [[ "$line" =~ ^[[:space:]]*([A-Za-z_][A-Za-z0-9_]*)=(.*)$ ]] || continue
    key="${BASH_REMATCH[1]}"
    [ -n "${!key+x}" ] && continue
    val="${BASH_REMATCH[2]}"
    val="${val#"${val%%[![:space:]]*}"}"
    if [[ "$val" =~ ^\"([^\"]*)\" ]]; then
      val="${BASH_REMATCH[1]}"
    elif [[ "$val" =~ ^\'([^\']*)\' ]]; then
      val="${BASH_REMATCH[1]}"
    else
      val="${val%%[[:space:]]#*}"
      val="${val%"${val##*[![:space:]]}"}"
    fi
    printf -v "$key" '%s' "$val"
  done < "$env_file"
}

require_env() {
  local var
  for var in "$@"; do
    [ -n "${!var:-}" ] || { echo "Error: ${var} is not set in .env (see .env.example)." >&2; exit 1; }
  done
}
