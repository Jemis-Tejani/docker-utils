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

# ---- Prerequisites (fail fast before downloading ~550MB) -----------------------------------------------------------
for cmd in curl javac jar mvn shasum; do
  command -v "${cmd}" >/dev/null 2>&1 || die "'${cmd}' is required but not found in PATH"
done
JAVAC_VER="$(javac -version 2>&1 | awk '{print $2}')"
[[ "${JAVAC_VER}" == 21.* ]] || die "JDK 21 is required (found javac ${JAVAC_VER:-unknown})"

[ -f "${SPARK_CLUSTER}/docker/Dockerfile" ] || die "spark-cluster not found at ${SPARK_CLUSTER} (check HERMES_ROOT in .env)"
SPARK_VERSION="$(sed -n 's/^ARG SPARK_VERSION=//p' "${SPARK_CLUSTER}/docker/Dockerfile" | head -n 1 | tr -d "\"'[:space:]")"
[ -n "${SPARK_VERSION}" ] || die "no 'ARG SPARK_VERSION=' in ${SPARK_CLUSTER}/docker/Dockerfile"

TMP="$(mktemp -d)"
trap 'rm -rf "${TMP}"' EXIT

# ---- Image build inputs --------------------------------------------------------------------------------------------
TGZ="spark-${SPARK_VERSION}-bin-hadoop3.tgz"
TGZ_URL="https://archive.apache.org/dist/spark/spark-${SPARK_VERSION}/${TGZ}"
mkdir -p "${DOWNLOADS}"
if [ ! -f "${DOWNLOADS}/${TGZ}" ]; then
  echo "==> Downloading ${TGZ}"
  curl -fL --retry 3 -o "${TMP}/${TGZ}" "${TGZ_URL}"
  echo "==> Verifying SHA-512 checksum for ${TGZ}"
  curl -fsSL --retry 3 -o "${TMP}/${TGZ}.sha512" "${TGZ_URL}.sha512"
  if grep -q ':' "${TMP}/${TGZ}.sha512"; then
    EXPECTED_SHA="$(sed 's/^.*://' "${TMP}/${TGZ}.sha512" | tr -cd '0-9a-fA-F' | tr '[:upper:]' '[:lower:]')"
  else
    EXPECTED_SHA="$(awk 'NR==1 {print tolower($1)}' "${TMP}/${TGZ}.sha512")"
  fi
  ACTUAL_SHA="$(shasum -a 512 "${TMP}/${TGZ}" | awk '{print tolower($1)}')"
  [ -n "${EXPECTED_SHA}" ] && [ "${EXPECTED_SHA}" = "${ACTUAL_SHA}" ] \
    || die "SHA-512 mismatch for ${TGZ} (expected ${EXPECTED_SHA:-empty}, got ${ACTUAL_SHA})"
  mv "${TMP}/${TGZ}" "${DOWNLOADS}/${TGZ}"
fi
# The Dockerfile extracts the one tarball present
find "${DOWNLOADS}" -maxdepth 1 -name 'spark-*-bin-hadoop3.tgz' ! -name "${TGZ}" -delete
cp "${SPARK_CLUSTER}/scripts/patch_vulnerabilities.py" "${DOWNLOADS}/"

# ---- Connector jars ------------------------------------------------------------------------------------------------
# dependencies.sh calls `wget ...` (absent on macOS by default): a curl stand-in keeps one code path everywhere.
mkdir -p "${TMP}/bin" "${TMP}/work" "${TMP}/spark/jars" "${TMP}/hermes" "${TMP}/staged-jars"
cat > "${TMP}/bin/wget" << 'EOF'
#!/bin/sh
set -eu
out=""
dir=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    -O|--output-document) out="$2"; shift 2 ;;
    --output-document=*)  out="${1#*=}"; shift ;;
    -P|--directory-prefix) dir="$2"; shift 2 ;;
    --directory-prefix=*)  dir="${1#*=}"; shift ;;
    -q|--quiet|-nv|--no-verbose|-nc|--no-clobber|-c|--continue) shift ;;
    -t|--tries) shift 2 ;;
    --tries=*)  shift ;;
    --) shift; break ;;
    -*) shift ;;
    *) break ;;
  esac
done
[ -n "${dir}" ] && mkdir -p "${dir}"
for url in "$@"; do
  if [ -n "${out}" ]; then
    curl -fsSL --retry 3 -o "${out}" "${url}" || exit 1
  elif [ -n "${dir}" ]; then
    (cd "${dir}" && curl -fsSL --retry 3 -O "${url}") || exit 1
  else
    curl -fsSL --retry 3 -O "${url}" || exit 1
  fi
done
EOF
chmod +x "${TMP}/bin/wget"

echo "==> Downloading connector jars (spark-cluster/scripts/dependencies.sh)"
(cd "${TMP}/work" && PATH="${TMP}/bin:${PATH}" SPARK_HOME="${TMP}/spark" bash "${SPARK_CLUSTER}/scripts/dependencies.sh")

# ---- Hermes plugins ------------------------------------------------------------------------------------------------
echo "==> Building Hermes plugins (spark-cluster/scripts/build-jars.sh)"
bash "${SPARK_CLUSTER}/scripts/build-jars.sh" "${TMP}/hermes" "$@"

# ---- Replace spark-jars/ safely (copy new jars first, then prune stale ones) ---------------------------------------
shopt -s nullglob
spark_jars=("${TMP}/spark/jars/"*.jar)
hermes_jars=("${TMP}/hermes/"*.jar)
(( ${#spark_jars[@]} > 0 )) || die "no connector jars produced in ${TMP}/spark/jars"
(( ${#hermes_jars[@]} > 0 )) || die "no Hermes plugin jars produced in ${TMP}/hermes"

cp "${spark_jars[@]}" "${hermes_jars[@]}" "${TMP}/staged-jars/"
mkdir -p "${OUT}"
cp "${TMP}/staged-jars/"*.jar "${OUT}/"
for existing in "${OUT}"/*.jar; do
  [ -f "${TMP}/staged-jars/$(basename "${existing}")" ] || rm -f "${existing}"
done

echo "==> Synced $(find "${OUT}" -maxdepth 1 -name '*.jar' | wc -l | tr -d ' ') jars into spark-jars/ (Spark ${SPARK_VERSION})"
