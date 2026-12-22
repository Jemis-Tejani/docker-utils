# docker-utils

Local Docker Compose infrastructure for the **Hermes / Iidrak Enterprise Data Platform**.

This stack provides all local backing services required for development and testing across **Hermes CMS**, **Hermes Frontend**, **AI Studio**, **Spark Connect**, and **Catalog Connectors**.

---

## Table of Contents

- [Architecture Overview](#architecture-overview)
- [Prerequisites](#prerequisites)
- [Quick Start Guide](#quick-start-guide)
  - [1. Core Services (Default)](#1-core-services-default)
  - [2. Optional Services (ChromaDB)](#2-optional-services-chromadb)
  - [3. Local Catalog Connectors](#3-local-catalog-connectors)
  - [4. Observability (OpenObserve + OTel Collector)](#4-observability-openobserve--otel-collector)
- [Service Image Updater (`hermes-service-updater.sh`)](#service-image-updater-hermes-service-updatersh)
- [Keycloak Local Setup (`keycloak-setup.sh`)](#keycloak-local-setup-keycloak-setupsh)
- [Local MLflow Server (`mlflow.sh`)](#local-mlflow-server-mlflowsh)
- [Services Matrix](#services-matrix)
- [Service Details](#service-details)
  - [Core Services](#core-services)
    - [Keycloak (SSO / IAM)](#keycloak-sso--iam)
    - [Spark Connect & Web UI](#spark-connect--web-ui)
    - [Redis (Cache & Queues)](#redis-cache--queues)
    - [Private Docker Registry](#private-docker-registry)
    - [PostgreSQL with pgvector](#postgresql-with-pgvector)
    - [ngrok Tunnel (Ollama LLM)](#ngrok-tunnel-ollama-llm)
    - [OpenObserve + OpenTelemetry Collector](#openobserve--opentelemetry-collector)
  - [Optional Services](#optional-services)
    - [ChromaDB (Vector Database)](#chromadb-vector-database)
  - [Catalog Connectors](#catalog-connectors)
    - [MySQL 8.0](#mysql-80)
    - [MongoDB 7.0](#mongodb-70)
    - [MSSQL (Azure SQL Edge)](#mssql-azure-sql-edge)
    - [PrestoDB](#prestodb)
    - [Trino](#trino)
    - [SQLite (In-Memory)](#sqlite-in-memory)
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
│ • Postgres+pgvector (5432)   ││   (Profile: "optional")  ││ • Presto (Port 8089)         │
│ • Local Registry (Port 5001) ││                          ││ • Trino (Port 8082)          │
│ • OpenObserve (Port 5080)    ││                          ││ • Sybase (Port 5002)         │
│ • OTel Collector (4317/4318) ││                          ││ • SQLite (In-Memory / Port 0)│
└──────────────────────────────┘└──────────────────────────┘└──────────────────────────────┘
```

---

## Prerequisites

1. **Docker Desktop** (Engine 20.10+ and Docker Compose V2 plugin).
2. **Apple Silicon (M1/M2/M3/M4) or Intel Mac / Linux** with at least 8 GB RAM allocated to Docker.
3. **Ollama** installed on the host machine running at `localhost:11434` (if testing local LLMs via ngrok).
4. Free local ports: `8080`, `15002`, `4040`, `6379`, `5001`, `5432`, `4041`, `5080`, `4317`, `4318` (plus `3307`, `27017`, `1433`, `8089`, `8082`, `5002`, `8000` when connectors/ChromaDB are started).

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
cp spark-conf/spark-defaults.local.conf.example spark-conf/spark-defaults.local.conf
```
> **Important:** Without `spark-defaults.local.conf`, the Spark Lakehouse container will boot, but **CatalogRegister and Keycloak catalog authentication will fail**. Fill in `spark.nexaris.keycloak.token.url`, `client.id`, and `client.secret` from CMS App Config.

#### Step 0.3: Sync Spark with `spark-cluster`
Sync the connector + Hermes plugin jars and the Spark image build inputs from the sibling `spark-cluster` repo (needs JDK 21, Maven, curl), then build the image:
```bash
./scripts/sync-spark-jars.sh
docker compose build spark-lakehouse
```
See [`spark-jars/README.md`](spark-jars/README.md) for details.

---

### 1. Core Services (Default)

Starts all core services needed for day-to-day Hermes development (**Keycloak, Spark Connect, Redis, Registry, Postgres with pgvector, ngrok, OpenObserve, and the OpenTelemetry Collector**):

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

> **Note:** Catalog connectors and ChromaDB are configured under profiles and **will not** start with `docker compose up -d`, preserving your system's RAM and CPU.

---

### 2. Optional Services (ChromaDB)

ChromaDB is a local vector database used for AI Studio RAG (Retrieval-Augmented Generation) and semantic search:

```bash
# Start ChromaDB
docker compose up -d chromadb

# Check ChromaDB status
docker compose ps chromadb

# Stop ChromaDB
docker compose stop chromadb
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
| OTLP HTTP | `http://localhost:4318` | `http://otel-collector:4318` |
| OTLP gRPC | `localhost:4317` | `otel-collector:4317` |
| OpenObserve UI / API | `http://localhost:5080` | `http://openobserve:5080` |

The collector exports to `http://openobserve:5080/api/default` with HTTP Basic auth (`ZO_ROOT_USER_EMAIL`:`ZO_ROOT_USER_PASSWORD`). Config: `otel-collector/config.yaml`. Data dir: `./openobserve-data` (gitignored).

---

## Service Image Updater (`hermes-service-updater.sh`)

Use `./hermes-service-updater.sh` for an interactive, menu-driven workflow to rebuild, update, and clean local **OpenMetadata** and **Keycloak** images on Apple Silicon (`linux/arm64`) without manually editing version numbers:

```bash
./hermes-service-updater.sh
```

- **Two-Level Interactive Menu:**
  - **OpenMetadata:** `Update Ingestion Only`, `Update Server Only`, `Update Both Services`, or `Clean Only`
  - **Keycloak:** `Update Keycloak` *(pulls `../hermes-keycloak-strapi-spi`, builds SPI & login theme jars, rebuilds `hermes-keycloak:local-arm64`, cleans git build artifacts, force-recreates the container)* or `Clean Only`
- **Zero Hardcoded Versions:** Reads target image tags directly from `../hermes-openmetadata/docker/hermes/docker-compose.yml` and `./docker-compose.yml`.
- **Automatic Storage Cleanup:** Removes older image versions, dangling `<none>` layers, and Docker build cache after updates.
- **Data Safe:** Never removes Docker volumes or `./keycloak-data`.

---

## Keycloak Local Setup (`keycloak-setup.sh`)

Run `./keycloak-setup.sh` after `local-keycloak-sso` is up to bootstrap or sync the local Keycloak realm, roles, OIDC clients, protocol mappers, `nexaris` login theme, and Strapi user storage provider via REST APIs:

```bash
./keycloak-setup.sh
```

- **Auto-Detection:** Probes ports `8090` and `8080` (`/` and `/keycloak` prefixes) and authenticates against the `master` realm.
- **Idempotent Sync:** Creates or updates realm `default_gmail_5`, service/frontend clients (including `service-sql-gateway`, `service-opa-bundle`, `service-mlflow`, `cms-service`, `cms-mlflow-service`), audience/`Is Admin Mapper`/`mlflow-service-email` mappers, and the local `realm roles to groups` mapper on `service-mlflow`.
- **Overrides (Env Vars):** `REALM_NAME` (`default_gmail_5`), `DOMAIN` (`localhost`), `ADMIN_USER` (`admin`), `ADMIN_PASSWORD` (`admin`), and `STRAPI_BASE_URL` (`http://host.docker.internal:1337`).

---

## Local MLflow Server (`mlflow.sh`)

Run `./mlflow.sh` to start a local MLflow tracking server on port `9005` protected by Keycloak OIDC (`mlflow-oidc-auth==7.3.5`):

```bash
./mlflow.sh
```

- **Prerequisites:** Reads `HERMES_ROOT` and `MLFLOW_*` settings from `.env`, uses `${HERMES_ROOT}/hermes-ai-studio-service/.venv`, and requires Keycloak to be reachable at `MLFLOW_KEYCLOAK_URL`.
- **Local Storage & Seeding:** Stores `mlflow.db`, `auth.db`, and `mlruns/` in `${HERMES_ROOT}/mlflow_data/` and seeds Hermes service accounts into `auth.db` on startup.
- **Process Management:** Checks port `9005` for conflicts before launch, installs `mlflow-oidc-auth==7.3.5` if missing, and shuts down cleanly on `Ctrl+C`.

---

## Services Matrix

| Service | Container Name | Profile | Image | Host Port | In-Container Port | Volume / Data Dir | Description |
|---|---|---|---|---|---|---|---|
| **keycloak** | `local-keycloak-sso` | *(default)* | `hermes-keycloak:local-arm64` | `8080` | `8080` | `./keycloak-data` | Identity & Access Management (SSO) |
| **spark-lakehouse** | `local-spark-lakehouse` | *(default)* | `hermes-spark-lakehouse:local` (local build: spark-cluster's Spark + JDK 21) | `15002`, `7077`, `8085`, `4040` | `15002`, `7077`, `8080`, `4040` | `./spark-data`, `./spark-conf`, `./spark-jars` | Spark Connect + Master/Worker (same Spark/jars as spark-cluster; laptop memory caps) |
| **redis** | `local-redis-cache` | *(default)* | `redis:8.8.0` | `6379` | `6379` | `./redis-data` | In-memory key-value store with AOF |
| **registry** | `local-docker-registry` | *(default)* | `registry:2` | `5001` | `5000` | `./registry-data` | Local private Docker V2 image registry |
| **pgvector** | `local-postgres-vector` | *(default)* | `pgvector/pgvector:pg16` | `5432` | `5432` | `./postgres-data`, `./init-scripts/postgres` | PostgreSQL 16 + pgvector + pg_stat_statements |
| **ngrok** | `local-ngrok-tunnel` | *(default)* | `ngrok/ngrok:latest` | `4041` | `4040` | `./ngrok-data` | Tunnels host Ollama (:11434) to public URL |
| **openobserve** | `local-openobserve` | *(default)* | `public.ecr.aws/zinclabs/openobserve:latest` | `5080` | `5080` | `./openobserve-data` | Traces, logs, and metrics UI (ARM64) |
| **otel-collector** | `local-otel-collector` | *(default)* | `otel/opentelemetry-collector-contrib:latest` | `4317`, `4318` | `4317`, `4318` | `./otel-collector/config.yaml` | OTLP receiver → OpenObserve |
| **chromadb** | `local-chromadb-vectordb` | `optional` | `chromadb/chroma:1.5.3` | `8000` | `8000` | `./chromadb-data` | Local Vector Database for RAG & Embeddings |
| **mysql** | `local-mysql-connector` | `connectors` | `mysql:8.0` | `3307` | `3306` | `./mysql-data` | MySQL 8.0 Catalog Connector |
| **mongodb** | `local-mongodb-connector` | `connectors` | `mongo:7.0` | `27017` | `27017` | `./mongodb-data` | MongoDB 7.0 Document Store Connector |
| **mssql** | `local-mssql-connector` | `connectors` | `mcr.microsoft.com/azure-sql-edge:latest` | `1433` | `1433` | `./mssql-data` | MS SQL Server (Azure SQL Edge Developer) |
| **presto** | `local-presto-engine` | `connectors` | `prestodb/presto:latest` | `8089` | `8080` | None | PrestoDB Distributed SQL Query Engine |
| **trino** | `local-trino-engine` | `connectors` | `trinodb/trino:latest` | `8082` | `8080` | None | Trino Distributed SQL Query Engine |
| **sybase** | `local-sybase-connector` | `connectors` | `datagrip/sybase:16.0` | `5002` | `5000` | None *(ephemeral)* | SAP Sybase Adaptive Server Enterprise (ASE) 16.0 |

---

## Service Details

### Core Services

#### Keycloak (SSO / IAM)
- **URL:** [http://localhost:8080](http://localhost:8080)
- **Admin Credentials:** `admin` / `admin`
- **Image:** `hermes-keycloak:local-arm64` *(built locally from `../hermes-keycloak-strapi-spi` — no registry push required)*
- **Purpose:** Manages authentication, user federation, enterprise realms, and OAuth2/OIDC clients for Hermes CMS.
- **Data Persistence:** `./keycloak-data`
- **Quick Update (Recommended):** Run `./hermes-service-updater.sh` and select **`2) Keycloak`** ➔ **`1) Update Keycloak`**.
- **Build / Update Locally (Manual Steps — Apple Silicon `linux/arm64`):**
  ```bash
  # 1. Pull latest changes and build both provider jars (SPI + login theme)
  cd ../hermes-keycloak-strapi-spi
  git pull
  mvn -q clean package -DskipTests

  THEME_STAGE=$(mktemp -d)
  mkdir -p "$THEME_STAGE/theme" "$THEME_STAGE/META-INF"
  cp -R login-theme/themes/. "$THEME_STAGE/theme/"
  cp login-theme/META-INF/keycloak-themes.json "$THEME_STAGE/META-INF/"
  find "$THEME_STAGE" -name ".DS_Store" -delete
  (cd "$THEME_STAGE" && jar --create --file "$THEME_STAGE/nexaris-login-theme.jar" META-INF theme)
  mv "$THEME_STAGE/nexaris-login-theme.jar" login-theme/nexaris-login-theme.jar
  rm -rf "$THEME_STAGE"

  # 2. Build the local arm64 image
  DOCKER_BUILDKIT=1 docker buildx build \
    --platform linux/arm64 \
    --tag hermes-keycloak:local-arm64 \
    --load \
    .

  # 3. (Optional) Discard compiled jar diffs in git
  git checkout -- .

  # 4. Recreate only the keycloak container (preserves ./keycloak-data)
  cd ../docker-utils
  docker compose up -d --force-recreate keycloak
  docker image prune -f
  ```

#### Spark Lakehouse (Connect + Master/Worker)
- **Spark Connect Endpoint:** `sc://localhost:15002`
- **Spark Master UI:** [http://localhost:8085](http://localhost:8085)
- **Spark App UI:** [http://localhost:4040](http://localhost:4040)
- **Image:** `hermes-spark-lakehouse:local` ([Dockerfile](docker/spark-lakehouse/Dockerfile)) — the Spark version, CVE-patched Spark jars and JDK 21 of `spark-cluster`, without its Python/Torch/OCR/OTel stack.
- **Sync:** `./scripts/sync-spark-jars.sh` then `docker compose up -d --build spark-lakehouse` (see [`spark-jars/README.md`](spark-jars/README.md)).
- **Resources:** laptop-only caps in compose (`SPARK_*` ≈ 512m, `mem_limit` 1792m) — **not** production chart sizes. The container refuses to start if the JVM heaps exceed 80% of `mem_limit`.
- **Purpose:** Local Hermes Spark for SQL Editor / Connect (`SparkSession.builder.remote("sc://localhost:15002").getOrCreate()`), with Iceberg/Delta jars and CatalogRegister.
- **Start/Stop:** Docker Desktop, or `docker compose up -d spark-lakehouse` / `docker compose stop spark-lakehouse`
- **Data Persistence:** `./spark-data`, config in `./spark-conf`, jars in `./spark-jars`.
  > **Note (Mac-Only Mount):** The volume mount `/var/folders:/var/folders` in `docker-compose.yml` is **macOS-specific** (mounts macOS host temporary directories for local file exchanges). If running on **Linux**, this mount is not needed and can be safely commented out or removed.

#### Redis (Cache & Queues)
- **Endpoint:** `localhost:6379`
- **Purpose:** Used for caching, background task coordination, and session states.
- **Config:** Append-Only File (AOF) persistence enabled (`--appendonly yes`).
- **Data Persistence:** `./redis-data`

#### Private Docker Registry
- **Endpoint:** [http://localhost:5001](http://localhost:5001) (API: `/v2/`)
- **Purpose:** Local OCI/Docker container image registry for storing custom models, containers, and pipelines.
- **Config:** `REGISTRY_STORAGE_DELETE_ENABLED=true` enables garbage collection and tag deletion.
- **Data Persistence:** `./registry-data`

#### PostgreSQL with pgvector
- **Host / Port:** `localhost:5432`
- **Database:** `postgres`
- **User / Password:** `postgres` / `postgres`
- **Extensions:**
  - `vector`: Enters AI vector embeddings support for AI Studio and Semantic Search.
  - `pg_stat_statements`: Enabled via `command: postgres -c shared_preload_libraries=pg_stat_statements` for query performance monitoring and diagnostics.
- **Init Script:** Automatically loaded from `./init-scripts/postgres/01-create-extensions.sql` on first startup.
- **Data Persistence:** `./postgres-data`

#### ngrok Tunnel (Ollama LLM)
- **Public URL:** `https://your-domain.ngrok-free.dev` (or assigned dynamic URL)
- **Inspector Web UI:** [http://localhost:4041](http://localhost:4041)
- **Target:** `host.docker.internal:11434` (Ollama running locally on host)
- **Configuration:** Declarative endpoints configured in `./ngrok-data/ngrok.yml` (for custom/reserved domains, copy to `./ngrok-data/ngrok.local.yml` and set `NGROK_CONFIG` in `.env`).
- **Traffic Policy:** Rewrites incoming HTTP `Host` header to `localhost:11434` inside `ngrok.yml` (replaces deprecated `--host-header=rewrite`) to prevent Ollama from rejecting requests with `403 Forbidden` / `Invalid Host Header`.
- `extra_hosts: ["host.docker.internal:host-gateway"]`: Ensures container can reliably resolve host machine networking across Docker Desktop releases.

#### OpenObserve + OpenTelemetry Collector
- **UI:** [http://localhost:5080](http://localhost:5080)
- **Login:** `ZO_ROOT_USER_EMAIL` / `ZO_ROOT_USER_PASSWORD` in `.env` (example: `root@example.com` / `Complexpass#123`)
- **OTLP from the host:** `OTEL_EXPORTER_OTLP_ENDPOINT=http://localhost:4318` (HTTP) or `http://localhost:4317` (gRPC)
- **Purpose:** Local traces, logs, and metrics for Hermes CMS and other microservices. `ZO_TELEMETRY=false` disables OpenObserve's own phone-home telemetry. `ZO_DATA_DIR=/data`.
- **Pipeline:** apps → collector (`4317` gRPC / `4318` HTTP) → `http://openobserve:5080/api/default` (Basic auth). Collector `depends_on` OpenObserve; OTLP export retries if OpenObserve is still booting.
- **Data Persistence:** `./openobserve-data`
- **Memory:** OpenObserve `512m`, collector `256m`.

---

### Optional Services

#### ChromaDB (Vector Database)
- **Endpoint:** [http://localhost:8000](http://localhost:8000)
- **Profile:** `optional` (started via `docker compose up -d chromadb`)
- **Purpose:** Document vector database for Hermes AI Studio RAG pipelines, semantic similarity search, and LLM Agent knowledge grounding.
- **Data Persistence:** `./chromadb-data`

---

### Catalog Connectors

#### MySQL 8.0
- **Container Port:** `3306` ➔ **Host Port:** `3307`
- **Database:** `testdb`
- **User / Password:** `root` / `root`
- **Data Persistence:** `./mysql-data`

#### MongoDB 7.0
- **Container Port:** `27017` ➔ **Host Port:** `27017`
- **Database:** `testdb`
- **User / Password:** `root` / `rootpassword`
- **Data Persistence:** `./mongodb-data`

#### MSSQL (Azure SQL Edge)
- **Container Port:** `1433` ➔ **Host Port:** `1433`
- **Database:** `master`
- **User / Password:** `sa` / `Password@123`
- **Edition:** Developer (`MSSQL_PID: "Developer"`, EULA accepted)
- **Data Persistence:** `./mssql-data`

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

#### SQLite (In-Memory)
- **Mode:** In-Memory (`:memory:`)
- **Host / Port:** `localhost` / `0`
- **Database Name:** `main`
- **Purpose:** Zero-container, zero-file lightweight testing for Hermes Data Catalog.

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

All persistent state is stored in bind-mounted directories within `docker-utils/`:

```
docker-utils/
├── keycloak-data/      # Keycloak realm, user, and client state
├── spark-data/         # Spark warehouse, checkpoint, and Ivy cache
├── redis-data/         # Redis appendonly file (AOF)
├── registry-data/      # Docker image blobs and manifests
├── postgres-data/      # PostgreSQL system catalogs and vector tables
├── ngrok-data/         # ngrok logs and session configs
├── openobserve-data/   # OpenObserve traces, logs, and metrics
├── chromadb-data/      # ChromaDB collections and vector indices
├── mysql-data/         # MySQL InnoDB tablespaces
├── mongodb-data/       # MongoDB WiredTiger storage engine data
└── mssql-data/         # MS SQL Server MDF/LDF database files
```

- These directories are preserved across `docker compose down` and system reboots.
- All data directories are excluded from Git via `.gitignore`.
- To completely reset any single service to factory defaults, stop the container, delete only that specific `-data` folder, and start the service again.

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
   Ensure `traffic_policy` with `host: localhost:11434` is configured in `ngrok-data/ngrok.yml` (replacing deprecated `--host-header=rewrite`) so Ollama's local DNS rebinding protection accepts forwarded requests.
4. **Connection Refused in OpenMetadata Ingestion:**  
   Verify you are using `host.docker.internal` rather than `localhost` in the Hermes GUI connector form.
5. **Port conflict on port 5000 (macOS AirPlay / ControlCenter):**  
   On macOS, `ControlCenter` (AirPlay Receiver) listens on port `5000` by default, and local Registry uses port `5001`. Therefore, Sybase's internal port `5000` is mapped to host port **`5002`** (`5002:5000`) to prevent any port collisions.
6. **Linux Setup & `/var/folders` mount:**  
   The volume mount `/var/folders:/var/folders` under `spark-lakehouse` is specific to **macOS** temporary directories (`$TMPDIR`). On Linux hosts, this path does not exist. If you are on Linux, comment out or remove `- /var/folders:/var/folders` from `docker-compose.yml`.
