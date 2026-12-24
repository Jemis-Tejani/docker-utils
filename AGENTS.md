# AGENTS.md

Repository guidance for AI coding agents and code auditors working in `docker-utils`.

## Scope
This repository is a **local-only development stack for macOS (Apple Silicon / `linux/arm64`)**. It is not used for production deployments or Linux/Intel hosts.

## Intentional Design Decisions (Do Not Flag or Change Without Asking)
1. **macOS (Apple Silicon) Only:** `linux/arm64` platform settings (`scripts/hermes-service-updater.sh`, `hermes-keycloak:local-arm64`) and the `/var/folders:/var/folders` bind mount in `docker-compose.yml` are intentional for local Mac workflows. Do not add Linux portability shims or override files unless explicitly requested.
2. **Rolling `:latest` Image Tags:** Services in `docker-compose.yml` intentionally use `:latest` where configured so local development always picks up upstream updates on pull. Do not pin them unless explicitly requested.
3. **Aggressive Build Cache Cleanup:** `docker builder prune -a -f` in `scripts/hermes-service-updater.sh` is intentional — saving Mac SSD storage is prioritized over faster rebuild times.
4. **Post-Build `git checkout -- .` in Keycloak Updater:** `git -C "$KEYCLOAK_REPO" checkout -- .` after building `hermes-keycloak:local-arm64` in `scripts/hermes-service-updater.sh` is intentional to discard freshly generated build artifacts (e.g. `nexaris-login-theme.jar`) so compiled diffs are not left dirty or accidentally pushed.
