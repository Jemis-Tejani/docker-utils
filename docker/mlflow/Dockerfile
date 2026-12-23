# Local-only MLflow tracking server with Keycloak OIDC auth (mlflow-oidc-auth).
# Pinned to the same Python, MLflow, and OIDC plugin versions as hermes-mlflow/Dockerfile,
# without production-only extras (Azure Blob, PostgreSQL driver, OTel).
FROM python:3.12.3-slim-bookworm

RUN apt-get update && apt-get install -y --no-install-recommends curl tini \
    && rm -rf /var/lib/apt/lists/*

RUN pip install --no-cache-dir \
    mlflow==3.18.0 \
    mlflow-oidc-auth==7.3.5

# Suppress noisy upstream deprecation warnings (mlflow-oidc-auth -> authlib, mlflow -> starlette)
RUN printf '%s\n' \
    'import warnings' \
    'try:' \
    '    from authlib.deprecate import AuthlibDeprecationWarning' \
    '    warnings.filterwarnings("ignore", category=AuthlibDeprecationWarning)' \
    'except ImportError:' \
    '    pass' \
    > /usr/local/lib/python3.12/site-packages/sitecustomize.py

ENV PYTHONWARNINGS="ignore::DeprecationWarning:starlette"
ENV MLFLOW_DISABLE_AGENT_HINT=1

RUN groupadd --gid 1000 mlflow \
    && useradd --uid 1000 --gid mlflow --create-home --shell /usr/sbin/nologin mlflow \
    && mkdir -p /app /data \
    && chown -R mlflow:mlflow /app /data

WORKDIR /app
COPY --chown=mlflow:mlflow entrypoint.sh /app/entrypoint.sh
RUN chmod +x /app/entrypoint.sh

USER mlflow
EXPOSE 9005

ENTRYPOINT ["/usr/bin/tini", "--", "/app/entrypoint.sh"]
