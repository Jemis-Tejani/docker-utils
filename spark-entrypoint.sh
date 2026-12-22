#!/bin/bash
# Entrypoint of the local spark-lakehouse container: Spark Master + Worker + Spark Connect (:15002) in one container.
# Memory/cores come from docker-compose.yml (SPARK_DAEMON_MEMORY, SPARK_DRIVER_MEMORY, SPARK_EXECUTOR_MEMORY,
# SPARK_EXECUTOR_CORES); Connect starts like spark-cluster bin/start-master.sh (same app name and plugin).
set -euo pipefail

HERMES_JARS_DIR=/opt/spark/hermes-jars   # ./spark-jars
HERMES_CONF_DIR=/opt/hermes-spark-conf   # ./spark-conf
MASTER_URL=spark://127.0.0.1:7077

die() { echo "ERROR: $*" >&2; exit 1; }

# ---- Jars ----------------------------------------------------------------------------------------------------------
# Every jar spark-defaults.conf needs (SQL extensions, Delta catalog) plus the Hermes plugins; without one of them
# sessions or queries fail later with far less obvious errors.
for jar in iceberg-spark-runtime delta-spark user-access iidrak-de-dublication spark-catalog-register hermes-datalake; do
  compgen -G "${HERMES_JARS_DIR}/${jar}*.jar" > /dev/null \
    || die "${jar}*.jar is missing in ./spark-jars - run ./scripts/sync-spark-jars.sh (see spark-jars/README.md)"
done
# Linked into $SPARK_HOME/jars, where the production image has them. The links survive a container restart, so the
# previous set is removed first: a jar dropped by a later sync must not stay on the classpath.
find "${SPARK_HOME}/jars" -maxdepth 1 -type l -delete
ln -s "${HERMES_JARS_DIR}"/*.jar "${SPARK_HOME}/jars/"

# ---- Config: committed spark-defaults.conf + optional gitignored overlay (CatalogRegister Keycloak secrets) --------
cp "${HERMES_CONF_DIR}/spark-defaults.conf" "${SPARK_HOME}/conf/spark-defaults.conf"
if [ -f "${HERMES_CONF_DIR}/spark-defaults.local.conf" ]; then
  { echo; cat "${HERMES_CONF_DIR}/spark-defaults.local.conf"; } >> "${SPARK_HOME}/conf/spark-defaults.conf"
else
  echo "WARN: spark-conf/spark-defaults.local.conf not found - CatalogRegister Keycloak auth is unconfigured" \
       "(cp spark-conf/spark-defaults.local.conf.example spark-conf/spark-defaults.local.conf)." >&2
fi

mkdir -p /app/spark-iidrak/warehouse /app/spark-iidrak/spark-tmp /app/spark-iidrak/spark-events

# ---- Memory: fail fast instead of being OOM-killed later -----------------------------------------------------------
to_mb() {
  local v="${1,,}"
  case "${v}" in
    *g) echo $(( ${v%g} * 1024 )) ;;
    *m) echo "${v%m}" ;;
    *) die "memory value '$1' must end in m or g" ;;
  esac
}
heap_mb=$(( 2 * $(to_mb "${SPARK_DAEMON_MEMORY}") + $(to_mb "${SPARK_DRIVER_MEMORY}") + $(to_mb "${SPARK_EXECUTOR_MEMORY}") ))
limit="$(cat /sys/fs/cgroup/memory.max 2> /dev/null || echo max)"
if [ "${limit}" != max ]; then
  limit_mb=$(( limit / 1024 / 1024 ))
  (( heap_mb <= limit_mb * 80 / 100 )) \
    || die "JVM heaps (2 x daemon + driver + executor = ${heap_mb}m) exceed 80% of mem_limit (${limit_mb}m):" \
           "lower SPARK_*_MEMORY or raise mem_limit in docker-compose.yml"
fi
echo "Spark memory: daemon=${SPARK_DAEMON_MEMORY} x2, driver=${SPARK_DRIVER_MEMORY}, executor=${SPARK_EXECUTOR_MEMORY} (heaps ${heap_mb}m)"

# ---- Start ---------------------------------------------------------------------------------------------------------
start-master.sh
sleep 3
# The worker offers exactly what the single Connect executor needs
start-worker.sh --cores "${SPARK_EXECUTOR_CORES}" --memory "${SPARK_EXECUTOR_MEMORY}" "${MASTER_URL}"
sleep 3

# Spark Connect in the foreground (signals reach its JVM directly). spark-submit sizes the Connect server like a daemon
# (SPARK_DAEMON_MEMORY wins over --driver-memory), so drop the daemon value once the master and worker are up.
unset SPARK_DAEMON_MEMORY
exec spark-submit \
  --class org.apache.spark.sql.connect.service.SparkConnectServer \
  --name "Spark Connect server" \
  --master "${MASTER_URL}" \
  --driver-memory "${SPARK_DRIVER_MEMORY}" \
  --conf "spark.executor.memory=${SPARK_EXECUTOR_MEMORY}" \
  --conf "spark.executor.cores=${SPARK_EXECUTOR_CORES}" \
  --conf "spark.cores.max=${SPARK_EXECUTOR_CORES}" \
  --conf spark.plugins.defaultList=com.dataphion.spark.policy.jdbc.JdbcDialectPlugin
