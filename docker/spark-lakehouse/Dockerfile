# Local-only Spark Lakehouse image: the same Spark distribution, JDK 21 and CVE-patched Spark jars as
# spark-cluster/docker/Dockerfile, without the production extras (Python / Torch / OCR / OTel / Wolfi).
# Connectors + Hermes plugins are mounted at runtime from ./spark-jars (linked by spark-entrypoint.sh).
#
# Build context: this folder. ./scripts/sync-spark-jars.sh fills downloads/ with the Spark tarball of the version
# spark-cluster pins and spark-cluster's scripts/patch_vulnerabilities.py (which stops the build on a version skew).

# ---- Stage: Spark distribution, patched exactly like production ----------------------------------------------------
# Bind-mounted and extracted in a throwaway stage, so the ~550MB tarball never becomes an image layer.
FROM eclipse-temurin:21-jdk-noble AS spark-dist

RUN apt-get update && apt-get install -y --no-install-recommends curl python3 \
    && rm -rf /var/lib/apt/lists/*

RUN --mount=type=bind,source=downloads,target=/downloads \
    mkdir -p /opt/spark \
    && tar -xzf /downloads/spark-*-bin-hadoop3.tgz -C /opt/spark --strip-components=1 \
    && python3 /downloads/patch_vulnerabilities.py /opt/spark/jars

# ---- Runtime -------------------------------------------------------------------------------------------------------
FROM eclipse-temurin:21-jdk-noble

# procps: Spark sbin/ scripts use ps. tini: PID 1 that reaps the Master/Worker daemons and forwards signals.
RUN apt-get update && apt-get install -y --no-install-recommends procps tini \
    && rm -rf /var/lib/apt/lists/*

ENV SPARK_HOME=/opt/spark
ENV PATH="${SPARK_HOME}/bin:${SPARK_HOME}/sbin:${PATH}"

COPY --from=spark-dist /opt/spark/ ${SPARK_HOME}/

WORKDIR ${SPARK_HOME}

ENTRYPOINT ["/usr/bin/tini", "--"]
