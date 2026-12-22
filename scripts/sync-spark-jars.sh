#!/usr/bin/env bash
# Syncs the local Spark Lakehouse with the spark-cluster repo under HERMES_ROOT (.env):
#
#   spark-jars/                         connector jars (scripts/dependencies.sh, incl. the Gravitino patch)
#                                       + Hermes plugins and verified lib/ jars (scripts/build-jars.sh)
#   docker/spark-lakehouse/downloads/   Spark tarball of the version spark-cluster pins + scripts/patch_vulnerabilities.py
#
# Needs JDK 21 (javac, jar), Maven 3.9+ and curl. Rebuild the image afterwards when the Spark version changed:
#   docker compose up -d --build spark-lakehouse
#
# Usage: scripts/sync-spark-jars.sh [extra mvn args for build-jars.sh, e.g. -DskipTests]
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/load-env.sh
source "${ROOT}/scripts/load-env.sh"
load_env "${ROOT}/.env"
require_env HERMES_ROOT

SPARK_CLUSTER="${HERMES_ROOT%/}/spark-cluster"
OUT="${ROOT}/spark-jars"
DOWNLOADS="${ROOT}/docker/spark-lakehouse/downloads"

die() { echo "sync-spark-jars: error: $*" >&2; exit 1; }

[ -f "${SPARK_CLUSTER}/docker/Dockerfile" ] || die "spark-cluster not found at ${SPARK_CLUSTER} (check HERMES_ROOT in .env)"
SPARK_VERSION="$(sed -n 's/^ARG SPARK_VERSION=//p' "${SPARK_CLUSTER}/docker/Dockerfile" | head -n 1)"
[ -n "${SPARK_VERSION}" ] || die "no 'ARG SPARK_VERSION=' in ${SPARK_CLUSTER}/docker/Dockerfile"

TMP="$(mktemp -d)"
trap 'rm -rf "${TMP}"' EXIT

# ---- Image build inputs --------------------------------------------------------------------------------------------
TGZ="spark-${SPARK_VERSION}-bin-hadoop3.tgz"
mkdir -p "${DOWNLOADS}"
if [ ! -f "${DOWNLOADS}/${TGZ}" ]; then
  echo "==> Downloading ${TGZ}"
  curl -fL --retry 3 -o "${TMP}/${TGZ}" "https://archive.apache.org/dist/spark/spark-${SPARK_VERSION}/${TGZ}"
  mv "${TMP}/${TGZ}" "${DOWNLOADS}/${TGZ}"
fi
# The Dockerfile extracts the one tarball present
find "${DOWNLOADS}" -maxdepth 1 -name 'spark-*-bin-hadoop3.tgz' ! -name "${TGZ}" -delete
cp "${SPARK_CLUSTER}/scripts/patch_vulnerabilities.py" "${DOWNLOADS}/"

# ---- Connector jars ------------------------------------------------------------------------------------------------
# dependencies.sh calls `wget <url>...` (absent on macOS by default): a curl stand-in keeps one code path everywhere.
mkdir -p "${TMP}/bin" "${TMP}/work" "${TMP}/spark/jars" "${TMP}/hermes"
cat > "${TMP}/bin/wget" << 'EOF'
#!/bin/sh
for url; do curl -fsSL --retry 3 -O "${url}" || exit 1; done
EOF
chmod +x "${TMP}/bin/wget"

echo "==> Downloading connector jars (spark-cluster/scripts/dependencies.sh)"
(cd "${TMP}/work" && PATH="${TMP}/bin:${PATH}" SPARK_HOME="${TMP}/spark" bash "${SPARK_CLUSTER}/scripts/dependencies.sh")

# ---- Hermes plugins ------------------------------------------------------------------------------------------------
echo "==> Building Hermes plugins (spark-cluster/scripts/build-jars.sh)"
bash "${SPARK_CLUSTER}/scripts/build-jars.sh" "${TMP}/hermes" "$@"

# ---- Replace spark-jars/ only once everything above succeeded ------------------------------------------------------
mkdir -p "${OUT}"
find "${OUT}" -maxdepth 1 -name '*.jar' -delete
cp "${TMP}/spark/jars/"*.jar "${TMP}/hermes/"*.jar "${OUT}/"

echo "==> Synced $(find "${OUT}" -maxdepth 1 -name '*.jar' | wc -l | tr -d ' ') jars into spark-jars/ (Spark ${SPARK_VERSION})"
