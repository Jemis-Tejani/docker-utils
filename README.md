# docker-utils

Local Docker Compose infrastructure for the **Hermes / Iidrak Enterprise Data Platform**.

This stack provides all local backing services required for development and testing across **Hermes CMS**, **Hermes Frontend**, **AI Studio**, **Spark Connect**, and **Catalog Connectors**.

---

## Table of Contents

- [Architecture Overview](#architecture-overview)
- [Prerequisites](#prerequisites)
- [Quick Start Guide](#quick-start-guide)
  - [1. Core Services (Default)](#1-core-services-default)
  - [2. Optional Services (ChromaDB, MLflow, ngrok)](#2-optional-services-chromadb-mlflow-ngrok)
  - [3. Local Catalog Connectors](#3-local-catalog-connectors)
  - [4. Observability (OpenObserve + OTel Collector)](#4-observability-openobserve--otel-collector)
  - [5. Policy Engine (OPAL + inline OPA)](#5-policy-engine-opal--inline-opa)
- [Service Image Updater (`scripts/hermes-service-updater.sh`)](#service-image-updater-scriptshermes-service-updatersh)
- [Keycloak Local Setup (`scripts/keycloak-setup.sh`)](#keycloak-local-setup-scriptskeycloak-setupsh)
- [Services Matrix](#services-matrix)
- [Service Details](#service-details)
  - [Core Services](#core-services)
    - [Keycloak (SSO / IAM)](#keycloak-sso--iam)
    - [Spark Lakehouse (Connect + Master/Worker)](#spark-lakehouse-connect--masterworker)
    - [Redis (Cache & Queues)](#redis-cache--queues)
    - [Private Docker Registry](#private-docker-registry)
    - [PostgreSQL with pgvector](#postgresql-with-pgvector)
    - [OpenObserve + OpenTelemetry Collector](#openobserve--opentelemetry-collector)
  - [Optional Services](#optional-services)
    - [ChromaDB (Vector Database)](#chromadb-vector-database)
    - [MLflow (Experiment Tracking & OIDC)](#mlflow-experiment-tracking--oidc)
    - [ngrok Tunnel (Ollama LLM)](#ngrok-tunnel-ollama-llm)
  - [Catalog Connectors](#catalog-connectors)
    - [MySQL 8.0](#mysql-80)
    - [MongoDB 7.0](#mongodb-70)
    - [MSSQL (Azure SQL Edge)](#mssql-azure-sql-edge)
    - [PrestoDB](#prestodb)
    - [Trino](#trino)
    - [Sybase ASE 16.0](#sybase-ase-160)
- [Hermes Frontend GUI Connector Configuration](#hermes-frontend-gui-connector-configuration)
- [Data Persistence & Volumes](#data-persistence--volumes)
- [Maintenance & Troubleshooting](#maintenance--troubleshooting)

---

## Architecture Overview

```
                         ┌─────────────────────────────────────────┐
                         │   Hermes Frontend (React / localhost)    │
                         └────────────────────┬────────────────────┘
                                              │ API calls
                                              ▼
                         ┌─────────────────────────────────────────┐
                         │     Hermes CMS (Strapi / Koa API)       │
                         └──────┬─────────────┬─────────────┬──────┘
                                │             │             │
                ┌───────────────┘             │             └───────────────┐
                ▼                             ▼                             ▼
┌──────────────────────────────┐┌──────────────────────────┐┌──────────────────────────────┐
│        Core Services         ││      AI Infrastructure   ││      Catalog Connectors      │
│                              ││                          ││   (Profile: "connectors")    │
│ • Keycloak (Port 8080)       ││ • ngrok (Port 4041)      ││ • MySQL (Port 3307)          │
│ • Spark Connect (Port 15002) ││   └─► Ollama:11434       ││ • MongoDB (Port 27017)       │
│ • Redis (Port 6379)          ││ • ChromaDB (Port 8000)   ││ • MSSQL (Port 1433)          │
│ • Postgres+pgvector (5432)   ││ • MLflow (Port 9005)     ││ • Presto (Port 8089)         │
│ • Local Registry (Port 5001) ││   (Profile: "optional")  ││ • Trino (Port 8082)          │
│ • OpenObserve (Port 5080)    ││                          ││ • Sybase (Port 5002)         │
│ • OTel Collector (4317/4318) ││                          ││ • SQLite (In-Memory / Port 0)│
└──────────────────────────────┘└──────────────────────────┘└──────────────────────────────┘
```

---

## Prerequisites

1. **Docker Desktop** (Engine 20.10+ and Docker Compose V2 plugin).
2. **macOS on Apple Silicon (M1/M2/M3/M4)** with at least 8 GB RAM allocated to Docker *(this repo intentionally targets macOS Apple Silicon only)*.
3. **Ollama** installed on the host machine running at `localhost:11434` (if testing local LLMs via ngrok).
4. Free local ports: `8080`, `15002`, `7077`, `8085`, `4040`, `6379`, `5001`, `5432`, `5080`, `4317`, `4318`, `4319` (plus `7002`, `8181` for the `policy` profile, and `3307`, `27017`, `1433`, `8089`, `8082`, `5002`, `8000`, `9005`, `4041` when connectors/ChromaDB/MLflow/ngrok are started).

> **Intentional Local-Dev Design Decisions:** This repository targets **macOS (Apple Silicon) only** (`linux/arm64` builds, `/var/folders` mount), uses `:latest` tags where desired to stay updated locally, purges Docker build cache (`docker builder prune -a -f`) in `scripts/hermes-service-updater.sh` to save Mac SSD space, and runs `git checkout -- .` after Keycloak builds to discard generated jar diffs. See [`AGENTS.md`](AGENTS.md).

---

## Quick Start Guide

### 0. Environment & Secrets Configuration

Follow these preparation steps before starting the services for the first time:

#### Step 0.1: Copy Environment Template
Copy the environment template and customize credentials (e.g. set your `NGROK_AUTHTOKEN` if using ngrok):
```bash
cp .env.example .env
```

#### Step 0.2: Configure Spark CatalogRegister Secrets (Required for Spark Catalogs)
Spark Lakehouse automatically merges committed base configuration with an uncommitted local secret overlay. Copy the example file and supply your Keycloak client credentials from Hermes CMS:
```bash
cp config/spark/spark-defaults.local.conf.example config/spark/spark-defaults.local.conf
```
> **Important:** Without `config/spark/spark-defaults.local.conf`, the Spark Lakehouse container will boot, but **CatalogRegister and Keycloak catalog authentication will fail**. Fill in `spark.nexaris.keycloak.token.url`, `client.id`, and `client.secret` from CMS App Config.

#### Step 0.3: Sync Spark with `spark-cluster`
Sync the connector + Hermes plugin jars from the sibling `spark-cluster` repo (needs JDK 21, Maven, curl). The script automatically builds `hermes-spark-lakehouse:local` if missing (pass `--build` to force a rebuild) and cleans temporary build inputs afterwards:
```bash
./scripts/sync-spark-jars.sh
```
See [`artifacts/spark-jars/README.md`](artifacts/spark-jars/README.md) for details.

#### Step 0.4: Build Local Keycloak Image (First Time)
`keycloak` uses the locally built `hermes-keycloak:local-arm64` image (from `../hermes-keycloak-strapi-spi`). Build it once before starting the core stack:
```bash
./scripts/hermes-service-updater.sh   # Select: 2) Keycloak -> 1) Update Keycloak
```

---

### 1. Core Services (Default)

Starts all core services needed for day-to-day Hermes development (**Keycloak, Spark Connect, Redis, Registry, Postgres with pgvector, OpenObserve, and the OpenTelemetry Collector**):

```bash
# Start all core services in background
docker compose up -d

# View live logs for all core services
docker compose logs -f

# View live logs for a specific service (by Compose service name)
docker compose logs -f spark-lakehouse

# Or view live logs directly by container name
docker logs -f local-spark-lakehouse

# Stop all core services
docker compose down
```

> **Note:** Catalog connectors, ChromaDB, MLflow, and ngrok are configured under profiles and **will not** start with `docker compose up -d`, preserving your system's RAM and CPU.

---

### 2. Optional Services (ChromaDB, MLflow, ngrok)

ChromaDB (vector database for AI Studio RAG), MLflow (experiment tracking protected by Keycloak OIDC), and ngrok (tunnel for local Ollama) are configured under the `optional` profile:

```bash
# Start ChromaDB
docker compose up -d chromadb

# Start MLflow (builds local image on first run; waits for Keycloak to be healthy)
docker compose up -d --build mlflow

# Start ngrok (requires NGROK_AUTHTOKEN in .env and Ollama on :11434)
docker compose up -d ngrok

# Check status / logs
docker compose ps chromadb mlflow ngrok
docker compose logs -f mlflow

# Stop when not needed (frees RAM)
docker compose stop chromadb mlflow ngrok
```

---

### 3. Local Catalog Connectors

All catalog connectors are configured under the `connectors` profile to avoid unnecessary memory consumption:

```bash
# Start ALL catalog connectors at once
docker compose --profile connectors up -d

# Start individual connectors on demand
docker compose up -d mysql      # MySQL only (Port 3307)
docker compose up -d mongodb    # MongoDB only (Port 27017)
docker compose up -d mssql      # MS SQL Server only (Port 1433)
docker compose up -d presto     # Presto query engine only (Port 8089)
docker compose up -d trino      # Trino query engine only (Port 8082)
docker compose up -d sybase     # Sybase ASE 16.0 only (Port 5002)

# Stop all connectors
docker compose --profile connectors down

# Stop a single connector
docker compose stop mysql
```

---

### 4. Observability (OpenObserve + OTel Collector)

OpenObserve stores traces, logs, and metrics. The collector receives OTLP from processes on the host and forwards them to OpenObserve.

```bash
# Start only the observability pair
docker compose up -d openobserve otel-collector

# UI: http://localhost:5080
# Login: ZO_ROOT_USER_EMAIL / ZO_ROOT_USER_PASSWORD from .env
# (defaults: root@example.com / Complexpass#123)

docker compose ps openobserve otel-collector
docker compose logs -f otel-collector
```

Point local Hermes CMS, Python/FastAPI, and Java services at the collector on the host:

```bash
export OTEL_EXPORTER_OTLP_ENDPOINT=http://localhost:4318
export OTEL_EXPORTER_OTLP_PROTOCOL=http/protobuf
export OTEL_SERVICE_NAME=hermes-cms
```

| Signal | Host endpoint | In-container endpoint |
|---|---|---|
| OTLP HTTP (telemetry + `audit`/`policy`) | `http://localhost:4318` | `http://otel-collector:4318` |
| OTLP HTTP (`alerts` from OpenObserve) | `http://localhost:4319` | `http://otel-collector:4319` |
| OTLP gRPC | `localhost:4317` | `otel-collector:4317` |
| OpenObserve UI / API | `http://localhost:5080` | `http://openobserve:5080` |

The collector routes records with resource attribute `hermes.stream=audit` or `hermes.stream=policy` into OpenObserve's `audit` and `policy` streams, alerts on port `4319` into `alerts`, and everything else into `default` using HTTP Basic auth (`ZO_ROOT_USER_EMAIL`:`ZO_ROOT_USER_PASSWORD`). Config: `config/otel-collector/config.yaml`. Data dir: `./data/openobserve` (gitignored).

---

### 5. Policy Engine (OPAL + inline OPA)

OPAL + inline OPA run under the optional `policy` profile so daily dev stays lightweight (`0 MB` when stopped). It mirrors `one-click-application/helm-chart/iidrak-opal` using the same Rego policies and `KeycloakFetchProvider`.

1. Add the Keycloak `service-opa-bundle` client secret to `.env`:
   ```env
   OPAL_KEYCLOAK_REALM=default_gmail_5
   OPAL_KEYCLOAK_CLIENT_ID=service-opa-bundle
   OPAL_KEYCLOAK_CLIENT_SECRET=<client-secret>
   ```
2. Quick toggle (updates gitignored `config/spark/spark-defaults.local.conf`, starts/stops OPAL+OPA, and recreates `spark-lakehouse` — keeps git clean):
   ```bash
   ./scripts/policy-mode.sh on      # Enable OPAL/OPA + spark.policy.validate=true
   ./scripts/policy-mode.sh off     # Stop OPAL/OPA (~320 MB freed) + spark.policy.validate=false
   ./scripts/policy-mode.sh status  # Check current state & policy_version
   ```
   Manual commands:
   ```bash
   # Start OPAL init + server (:7002) + client with inline OPA (:8181)
   docker compose --profile policy up -d

   # Reload after editing .rego files in ../one-click-application/helm-chart/iidrak-opal/policies/iidrak
   docker compose --profile policy up -d --force-recreate opal-policy-init opal-server

   # Stop to free RAM
   docker compose --profile policy stop
   ```
3. Point local apps at it:
   - **Hermes CMS App Config (`opal_config`)**: `server_url = http://127.0.0.1:7002`, `opa_client_url = http://127.0.0.1:8181`, `client_id = service-opa-bundle`, `client_secret = <secret>` (plus `CMS_API_URL=http://host.docker.internal:1337` in `hermes-cms/.env` for live `opal.refresh()` pushes).
   - **AI Studio (`.env`)**: `OPA_URL=http://127.0.0.1:8181`
   - **Spark**: managed automatically via `./scripts/policy-mode.sh on|off` in gitignored `config/spark/spark-defaults.local.conf` (committed `spark-defaults.conf` stays `false`).

---

## Service Image Updater (`scripts/hermes-service-updater.sh`)

Use `./scripts/hermes-service-updater.sh` for an interactive, menu-driven workflow to rebuild, update, and clean local **OpenMetadata** and **Keycloak** images on Apple Silicon (`linux/arm64`) without manually editing version numbers:

```bash
./scripts/hermes-service-updater.sh
```

- **Two-Level Interactive Menu:**
  - **OpenMetadata:** `Update Ingestion Only`, `Update Server Only`, `Update Both Services`, or `Clean Only`
  - **Keycloak:** `Update Keycloak` *(pulls `../hermes-keycloak-strapi-spi`, builds SPI & login theme jars, rebuilds `hermes-keycloak:local-arm64`, cleans git build artifacts, force-recreates the container)* or `Clean Only`
- **Zero Hardcoded Versions:** Reads target image tags directly from `../hermes-openmetadata/docker/hermes/docker-compose.yml` and `./docker-compose.yml`.
- **Automatic Storage Cleanup:** Removes older image versions, dangling `<none>` layers, and Docker build cache after updates.
- **Data Safe:** Never removes Docker volumes or `./data/keycloak`.

---

## Keycloak Local Setup (`scripts/keycloak-setup.sh`)

Run `./scripts/keycloak-setup.sh` after `local-keycloak-sso` is up to bootstrap or sync the local Keycloak realm, roles, OIDC clients, protocol mappers, `nexaris` login theme, and Strapi user storage provider via REST APIs:

```bash
./scripts/keycloak-setup.sh
```

- **Auto-Detection:** Probes ports `8090` and `8080` (`/` and `/keycloak` prefixes) and authenticates against the `master` realm.
- **Idempotent Sync:** Creates or updates realm `default_gmail_5`, service/frontend clients (including `service-sql-gateway`, `service-opa-bundle`, `service-mlflow`, `cms-service`, `cms-mlflow-service`), audience/`Is Admin Mapper`/`mlflow-service-email` mappers, and the local `realm roles to groups` mapper on `service-mlflow`.
- **Overrides (Env Vars):** `REALM_NAME` (`default_gmail_5`), `DOMAIN` (`localhost`), `ADMIN_USER` (`admin`), `ADMIN_PASSWORD` (`admin`), and `STRAPI_BASE_URL` (`http://host.docker.internal:1337`).

---

## Services Matrix

| Service | Container Name | Profile | Image | Host Port | In-Container Port | Volume / Data Dir | Description |
|---|---|---|---|---|---|---|---|
| **keycloak** | `local-keycloak-sso` | *(default)* | `hermes-keycloak:local-arm64` | `8080` | `8080` | `./data/keycloak` | Identity & Access Management (SSO) |
| **spark-lakehouse** | `local-spark-lakehouse` | *(default)* | `hermes-spark-lakehouse:local` (local build: spark-cluster's Spark + JDK 21) | `15002`, `7077`, `8085`, `4040` | `15002`, `7077`, `8080`, `4040` | `./data/spark`, `./config/spark`, `./artifacts/spark-jars` | Spark Connect + Master/Worker (same Spark/jars as spark-cluster; laptop memory caps) |
| **redis** | `local-redis-cache` | *(default)* | `redis:8.8.0` | `6379` | `6379` | `./data/redis` | In-memory key-value store with AOF |
| **registry** | `local-docker-registry` | *(default)* | `registry:2` | `5001` | `5000` | `./data/registry` | Local private Docker V2 image registry |
| **pgvector** | `local-postgres-vector` | *(default)* | `pgvector/pgvector:pg16` | `5432` | `5432` | `./data/postgres`, `./config/postgres` | PostgreSQL 16 + pgvector + pg_stat_statements |
| **ngrok** | `local-ngrok-tunnel` | `optional` | `ngrok/ngrok:latest` | `4041` | `4040` | `./config/ngrok`, `./data/ngrok` | Tunnels host Ollama (:11434) to public URL |
| **openobserve** | `local-openobserve` | *(default)* | `public.ecr.aws/zinclabs/openobserve:latest` | `5080` | `5080` | `./data/openobserve` | Traces, logs, and metrics UI (ARM64) |
| **otel-collector** | `local-otel-collector` | *(default)* | `otel/opentelemetry-collector-contrib:latest` | `4317`, `4318`, `4319` | `4317`, `4318`, `4319` | `./config/otel-collector/config.yaml` | OTLP receiver → OpenObserve (`default`, `audit`, `policy`, `alerts`) |
| **opal-policy-init** | `local-opal-policy-init` | `policy` | `permitio/opal-server:latest` | — | — | `opal-policy-repo`, `../one-click-application/.../policies/iidrak` | One-shot git repo init for OPAL Rego policies |
| **opal-server** | `local-opal-server` | `policy` | `permitio/opal-server:latest` | `7002` | `7002` | `opal-policy-repo` | OPAL policy & data sync server |
| **opal-client** | `local-opal-client` | `policy` | `permitio/opal-client:latest` | `8181` | `8181` | `../one-click-application/.../custom_fetchers` | OPAL client with inline OPA (`KeycloakFetchProvider`) |
| **chromadb** | `local-chromadb-vectordb` | `optional` | `chromadb/chroma:1.5.3` | `8000` | `8000` | `./data/chromadb` | Local Vector Database for RAG & Embeddings |
| **mlflow** | `local-mlflow-tracking` | `optional` | `hermes-mlflow:local` (local build: `mlflow==3.18.0` + `mlflow-oidc-auth==7.3.5`) | `9005` | `9005` | `./data/mlflow` | Experiment tracking server with Keycloak OIDC |
| **mysql** | `local-mysql-connector` | `connectors` | `mysql:8.0` | `3307` | `3306` | `./data/mysql` | MySQL 8.0 Catalog Connector |
| **mongodb** | `local-mongodb-connector` | `connectors` | `mongo:7.0` | `27017` | `27017` | `./data/mongodb` | MongoDB 7.0 Document Store Connector |
| **mssql** | `local-mssql-connector` | `connectors` | `mcr.microsoft.com/azure-sql-edge:latest` | `1433` | `1433` | `./data/mssql` | MS SQL Server (Azure SQL Edge Developer) |
| **presto** | `local-presto-engine` | `connectors` | `prestodb/presto:latest` | `8089` | `8080` | None | PrestoDB Distributed SQL Query Engine |
| **trino** | `local-trino-engine` | `connectors` | `trinodb/trino:latest` | `8082` | `8080` | None | Trino Distributed SQL Query Engine |
| **sybase** | `local-sybase-connector` | `connectors` | `datagrip/sybase:16.0` | `5002` | `5000` | None *(ephemeral)* | SAP Sybase Adaptive Server Enterprise (ASE) 16.0 |

---

## Service Details

### Core Services

#### Keycloak (SSO / IAM)
- **URL:** [http://localhost:8080/keycloak](http://localhost:8080/keycloak)
- **Admin Credentials:** `KEYCLOAK_ADMIN` / `KEYCLOAK_ADMIN_PASSWORD` from `.env` (example: `admin` / `admin`)
- **Image:** `hermes-keycloak:local-arm64` *(built locally from `../hermes-keycloak-strapi-spi` — no registry push required)*
- **Purpose:** Manages authentication, user federation, enterprise realms, and OAuth2/OIDC clients for Hermes CMS.
- **Data Persistence:** `./data/keycloak`
- **Build / Update:** Run `./scripts/hermes-service-updater.sh` and select **`2) Keycloak`** ➔ **`1) Update Keycloak`** (pulls SPI & theme changes, packages both jars, rebuilds `hermes-keycloak:local-arm64`, recreates the container, and cleans old images).

#### Spark Lakehouse (Connect + Master/Worker)
- **Spark Connect Endpoint:** `sc://localhost:15002`
- **Spark Master UI:** [http://localhost:8085](http://localhost:8085)
- **Spark App UI:** [http://localhost:4040](http://localhost:4040)
- **Image:** `hermes-spark-lakehouse:local` ([Dockerfile](docker/spark-lakehouse/Dockerfile)) — the Spark version, CVE-patched Spark jars and JDK 21 of `spark-cluster`, without its Python/Torch/OCR/OTel stack.
- **Sync:** `./scripts/sync-spark-jars.sh` (or `./scripts/sync-spark-jars.sh --build` when Spark/patch versions change), then `docker compose up -d spark-lakehouse` (see [`artifacts/spark-jars/README.md`](artifacts/spark-jars/README.md)).
- **Resources:** laptop-only caps in compose (`SPARK_*` ≈ 512m, `mem_limit` 1792m) — **not** production chart sizes. The container refuses to start if the JVM heaps exceed 80% of `mem_limit`.
- **Purpose:** Local Hermes Spark for SQL Editor / Connect (`SparkSession.builder.remote("sc://localhost:15002").getOrCreate()`), with Iceberg/Delta jars and CatalogRegister.
- **Start/Stop:** Docker Desktop, or `docker compose up -d spark-lakehouse` / `docker compose stop spark-lakehouse`
- **Data Persistence:** `./data/spark`, config in `./config/spark`, jars in `./artifacts/spark-jars`.
  > **Note (macOS Mount):** `/var/folders:/var/folders` in `docker-compose.yml` mounts macOS host temporary directories (`$TMPDIR`) for local file exchanges.

#### Redis (Cache & Queues)
- **Endpoint:** `localhost:6379`
- **Purpose:** Used for caching, background task coordination, and session states.
- **Config:** Append-Only File (AOF) persistence enabled (`--appendonly yes`).
- **Data Persistence:** `./data/redis`

#### Private Docker Registry
- **Endpoint:** [http://localhost:5001](http://localhost:5001) (API: `/v2/`)
- **Purpose:** Local OCI/Docker container image registry for storing custom models, containers, and pipelines.
- **Config:** `REGISTRY_STORAGE_DELETE_ENABLED=true` enables garbage collection and tag deletion.
- **Data Persistence:** `./data/registry`

#### PostgreSQL with pgvector
- **Host / Port:** `localhost:5432`
- **Database:** `postgres`
- **User / Password:** `postgres` / `postgres`
- **Extensions:**
  - `vector`: Enters AI vector embeddings support for AI Studio and Semantic Search.
  - `pg_stat_statements`: Enabled via `command: postgres -c shared_preload_libraries=pg_stat_statements` for query performance monitoring and diagnostics.
- **Init Script:** Automatically loaded from `./config/postgres/01-create-extensions.sql` on first startup.
- **Data Persistence:** `./data/postgres`

#### OpenObserve + OpenTelemetry Collector
- **UI:** [http://localhost:5080](http://localhost:5080)
- **Login:** `ZO_ROOT_USER_EMAIL` / `ZO_ROOT_USER_PASSWORD` in `.env` (example: `root@example.com` / `Complexpass#123`)
- **OTLP from the host:** `OTEL_EXPORTER_OTLP_ENDPOINT=http://localhost:4318` (HTTP) or `http://localhost:4317` (gRPC). OpenObserve alerts send to `http://otel-collector:4319/v1/logs`.
- **Purpose:** Local traces, logs, metrics, audit trail (`audit`), policy decisions (`policy`), and alerts (`alerts`) for Hermes services. `ZO_TELEMETRY=false`, `ZO_COMPACT_DATA_RETENTION_DAYS=7`, `ZO_INGEST_ALLOWED_UPTO=168`, `ZO_AUTO_QUERY_ENABLED=true`, `ZO_MEM_TABLE_MAX_SIZE=256`.
- **Pipeline:** apps → collector (`4317` gRPC / `4318` HTTP / `4319` alerts) → `http://openobserve:5080/api/default` with `stream-name` routing (`audit`, `policy`, `alerts`, or `default`). Config: `config/otel-collector/config.yaml`.
- **Data Persistence:** `./data/openobserve`
- **Memory:** OpenObserve `1024m`, collector `256m`.

---

### Optional Services

#### ChromaDB (Vector Database)
- **Endpoint:** [http://localhost:8000](http://localhost:8000)
- **Profile:** `optional` (started via `docker compose up -d chromadb`)
- **Purpose:** Document vector database for Hermes AI Studio RAG pipelines, semantic similarity search, and LLM Agent knowledge grounding.
- **Data Persistence:** `./data/chromadb`

#### MLflow (Experiment Tracking & OIDC)
- **URL:** [http://localhost:9005](http://localhost:9005)
- **Profile:** `optional` (started via `docker compose up -d mlflow`; rebuild with `docker compose up -d --build mlflow` when MLflow/plugin versions change)
- **Image:** `hermes-mlflow:local` ([Dockerfile](docker/mlflow/Dockerfile)) — `python:3.12.3-slim-bookworm` with `mlflow==3.18.0` and `mlflow-oidc-auth==7.3.5`.
- **Config:** Reads `MLFLOW_*` variables from `.env`; requires `keycloak` to be running.
- **Startup Behavior:** Runs `mlflow db upgrade` and seeds Hermes service accounts (`service-account-service-mlflow`, `service-account-service-ai-studio`, `service-account-cms-service`) into `auth.db` automatically.
- **Data Persistence:** `./data/mlflow` (`mlflow.db`, `auth.db`, `mlruns/`)

#### ngrok Tunnel (Ollama LLM)
- **Public URL:** `https://your-domain.ngrok-free.dev` (or assigned dynamic URL)
- **Profile:** `optional` (started via `docker compose up -d ngrok`)
- **Inspector Web UI:** [http://localhost:4041](http://localhost:4041)
- **Target:** `host.docker.internal:11434` (Ollama running locally on host)
- **Configuration:** Declarative endpoints configured in `./config/ngrok/ngrok.yml` (for custom/reserved domains, copy to `./config/ngrok/ngrok.local.yml` and set `NGROK_CONFIG=/etc/ngrok/ngrok.local.yml` in `.env`).
- **Traffic Policy:** Rewrites incoming HTTP `Host` header to `localhost:11434` inside `ngrok.yml` (replaces deprecated `--host-header=rewrite`) to prevent Ollama from rejecting requests with `403 Forbidden` / `Invalid Host Header`.
- `extra_hosts: ["host.docker.internal:host-gateway"]`: Ensures container can reliably resolve host machine networking across Docker Desktop releases.

---

### Catalog Connectors

#### MySQL 8.0
- **Container Port:** `3306` ➔ **Host Port:** `3307`
- **Database:** `testdb`
- **User / Password:** `root` / `root`
- **Data Persistence:** `./data/mysql`

#### MongoDB 7.0
- **Container Port:** `27017` ➔ **Host Port:** `27017`
- **Database:** `testdb`
- **User / Password:** `root` / `rootpassword`
- **Data Persistence:** `./data/mongodb`

#### MSSQL (Azure SQL Edge)
- **Container Port:** `1433` ➔ **Host Port:** `1433`
- **Database:** `master`
- **User / Password:** `sa` / `Password@123`
- **Edition:** Developer (`MSSQL_PID: "Developer"`, EULA accepted)
- **Data Persistence:** `./data/mssql`

#### PrestoDB
- **Container Port:** `8080` ➔ **Host Port:** `8089` *(port 8080 is reserved for Keycloak)*
- **User / Password:** `presto` / *(None)*
- **Catalog:** `system` (or `memory`, `tpch`, `tpcds`)
- **Purpose:** Distributed SQL query engine across heterogeneous data sources.

#### Trino
- **Container Port:** `8080` ➔ **Host Port:** `8082` *(ports 8080, 8081, 8089 are reserved)*
- **User / Password:** `admin` / *(None)*
- **Catalog:** `system` (or `tpch`, `tpcds`, `memory`)
- **Purpose:** Fast, distributed SQL query engine for big data and lakehouses.
- **Storage:** Ephemeral in-container storage (no host bind mount needed).

#### Sybase ASE 16.0
- **Container Port:** `5000` ➔ **Host Port:** `5002` *(ports 5000 and 5001 are reserved for macOS AirPlay and Docker Registry)*
- **Database:** `master` *(configurable via `SYBASE_DB` in `.env`)*
- **User / Password:** `sa` / `myPassword` *(configurable via `SYBASE_USER` / `SYBASE_PASSWORD` in `.env`)*
- **Platform Emulation:** `linux/amd64` (uses Apple Silicon Rosetta 2 translation)
- **Data Persistence:** None *(Ephemeral container storage managed by Docker)*
- **Purpose:** SAP Sybase Adaptive Server Enterprise (ASE) testing with `jconn4-16.3.4.jar` JDBC driver.

---

## Hermes Frontend GUI Connector Configuration

When testing or creating connector configurations under **Settings ➔ Connectors Configurations** in the Hermes Frontend (`localhost:3000`), enter these exact values:

| Connector Source | Host | Port | Username | Password | Database / Catalog | Connection Test Result | Notes |
|---|---|---|---|---|---|---|---|
| **Postgres** | `host.docker.internal` | `5432` | `postgres` | `postgres` | `postgres` | ✅ Passed (All Green) | Includes pgvector extension |
| **MySQL** | `host.docker.internal` | `3307` | `root` | `root` | `testdb` | ✅ Passed (All Green) | Host port 3307 |
| **MongoDB** | `host.docker.internal` | `27017` | `root` | `rootpassword` | `testdb` | ✅ Passed (All Green) | Mongo 7.0 standard auth |
| **MSSQL Consumer** | `host.docker.internal` | `1433` | `sa` | `Password@123` | `master` | ✅ Passed (All Green) | Azure SQL Edge Developer edition |
| **Presto** | `host.docker.internal` | `8089` | `presto` | *(leave blank)* | Catalog: `system` | ✅ Passed (All Green) | Default catalog `system` |
| **Trino** | `host.docker.internal` / `localhost` | `8082` | `admin` | *(leave blank)* | Catalog: `system` (or `tpch`) | ✅ Passed (All Green) | Default catalog `system` or `tpch` |
| **SyBase** | `host.docker.internal` | `5002` | `sa` | `myPassword` | `master` | ✅ Configured | SAP Sybase ASE 16.0 container |
| **SQLite** | `localhost` | `0` | *(leave blank)* | *(leave blank)* | `main` | ✅ Passed (All Green) | In-memory mode (no files required) |
| **ChromaDB** *(AI Studio)* | `host.docker.internal` | `8000` | *(None)* | *(None)* | Default collection | ✅ Active | For RAG & AI Agent vector stores |

> 💡 **Why `host.docker.internal`?**  
> OpenMetadata ingestion runs inside a Docker container (`openmetadata_ingestion`). To reach databases running on your host Mac's mapped ports from inside another container, always use `host.docker.internal` as the host.

---

## Data Persistence & Volumes

All persistent state is consolidated under `./data/` (gitignored):

```
docker-utils/
└── data/
    ├── keycloak/      # Keycloak realm, user, and client state
    ├── spark/         # Spark warehouse, checkpoint, and Ivy cache
    ├── redis/         # Redis appendonly file (AOF)
    ├── registry/      # Docker image blobs and manifests
    ├── postgres/      # PostgreSQL system catalogs and vector tables
    ├── ngrok/         # ngrok runtime state (auth-config.yml)
    ├── openobserve/   # OpenObserve traces, logs, and metrics
    ├── chromadb/      # ChromaDB collections and vector indices
    ├── mlflow/        # MLflow SQLite DBs (mlflow.db, auth.db) and mlruns/
    ├── mysql/         # MySQL InnoDB tablespaces
    ├── mongodb/       # MongoDB WiredTiger storage engine data
    └── mssql/         # MS SQL Server MDF/LDF database files
```

- These directories are preserved across `docker compose down` and system reboots.
- All data directories are excluded from Git via a single `data/` entry in `.gitignore`.
- To completely reset any single service to factory defaults, stop the container, delete only `data/<service>`, and start the service again.

---

## Maintenance & Troubleshooting

### Useful Commands

```bash
# Check status of all containers
docker compose ps -a

# Check resource consumption (CPU / RAM)
docker stats

# View logs with timestamp
docker compose logs -f -t <service_name>

# Restart a specific service
docker compose restart <service_name>

# Rebuild / re-pull images
docker compose pull
```

### Common Issues

1. **Port conflict on port 8080 / 8081 / 8089:**  
   Keycloak uses port `8080`, OpenMetadata Ingestion uses `8081`, and Presto uses `8089`. Trino's internal port `8080` is therefore mapped to host port **`8082`** to prevent port collisions.
2. **Postgres `pg_stat_statements` error:**  
   PostgreSQL requires `shared_preload_libraries=pg_stat_statements` at launch time. This is handled by the `command` attribute in `docker-compose.yml`.
3. **ngrok Ollama 403 Forbidden:**  
   Ensure `traffic_policy` with `host: localhost:11434` is configured in `config/ngrok/ngrok.yml` (replacing deprecated `--host-header=rewrite`) so Ollama's local DNS rebinding protection accepts forwarded requests.
4. **Connection Refused in OpenMetadata Ingestion:**  
   Verify you are using `host.docker.internal` rather than `localhost` in the Hermes GUI connector form.
5. **Port conflict on port 5000 (macOS AirPlay / ControlCenter):**  
   On macOS, `ControlCenter` (AirPlay Receiver) listens on port `5000` by default, and local Registry uses port `5001`. Therefore, Sybase's internal port `5000` is mapped to host port **`5002`** (`5002:5000`) to prevent any port collisions.
6. **Keycloak `OOM: Metaspace`:** The image ships the OpenTelemetry Java agent + audit SPI, so `JAVA_OPTS_APPEND` uses `-XX:MetaspaceSize=128m -XX:MaxMetaspaceSize=256m` with `mem_limit: 640m`.
7. **Spark `spark.policy.validate`:** Use `./scripts/policy-mode.sh on` or `./scripts/policy-mode.sh off` so OPAL/OPA and the gitignored `spark-defaults.local.conf` overlay always stay in sync (avoiding `Security engine unreachable` errors in SQL Editor).
