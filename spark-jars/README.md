# spark-jars (local lakehouse only)

Jars for `local-spark-lakehouse` are **not** committed. They are synced from the sibling
[`spark-cluster`](../../spark-cluster) repo, so the local container runs the same jars as production.

## Sync (first time, and after spark-cluster changes)

```bash
# From docker-utils — reads HERMES_ROOT from .env (needs JDK 21, Maven 3.9+, curl)
./scripts/sync-spark-jars.sh              # extra args go to Maven, e.g. -DskipTests
docker compose up -d --build spark-lakehouse
```

The script:

1. Downloads the connector jars of `spark-cluster/scripts/dependencies.sh` (incl. the Gravitino patch).
2. Builds the Hermes plugins + verified `lib/` jars with `spark-cluster/scripts/build-jars.sh`.
3. Replaces `./spark-jars/*.jar` with that set (old versions are removed) — only after steps 1–2 succeed.
4. Stages the image build inputs in `docker/spark-lakehouse/downloads/` (gitignored): the Spark tarball of the
   version `spark-cluster/docker/Dockerfile` pins and `spark-cluster/scripts/patch_vulnerabilities.py`.

Jar-only changes need just a restart (`docker compose restart spark-lakehouse`); `--build` matters when the Spark
version or the patch script changed.

## What must stay aligned with spark-cluster

| Piece | Source of truth |
|---|---|
| Spark version + CVE-patched Spark jars | `spark-cluster/docker/Dockerfile` (`ARG SPARK_VERSION`) + `scripts/patch_vulnerabilities.py` |
| JDK | 21 (`eclipse-temurin:21-jdk-noble`, as the production build stages) |
| Connector jars | `spark-cluster/scripts/dependencies.sh` |
| Hermes plugins (`user-access`, `spark-catalog-register`, `hermes-datalake`) + `lib/` jars | `spark-cluster/scripts/build-jars.sh` |

`spark-entrypoint.sh` refuses to start when a jar that `spark-conf/spark-defaults.conf` needs is missing.
Memory/cores (`SPARK_*` in `docker-compose.yml`) stay laptop-sized — they are **not** production chart values.
