#!/usr/bin/env bash
# Entrypoint of the local spark-lakehouse container: Spark Master + Worker + Spark Connect (:15002) in one container.
# Memory/cores come from docker-compose.yml (SPARK_DAEMON_MEMORY, SPARK_DRIVER_MEMORY, SPARK_EXECUTOR_MEMORY,
# SPARK_EXECUTOR_CORES); Connect starts like spark-cluster bin/start-master.sh (same app name and plugin).
set -euo pipefail

HERMES_JARS_DIR=/opt/spark/hermes-jars   # ./artifacts/spark-jars
HERMES_CONF_DIR=/opt/hermes-spark-conf   # ./config/spark
MASTER_URL=spark://127.0.0.1:7077

die() { echo "ERROR: $*" >&2; exit 1; }

# ---- Jars ----------------------------------------------------------------------------------------------------------
# Every jar spark-defaults.conf needs (SQL extensions, Delta catalog) plus the Hermes plugins; without one of them
# sessions or queries fail later with far less obvious errors.
for jar in iceberg-spark-runtime delta-spark user-access iidrak-de-dublication spark-catalog-register hermes-datalake; do
  compgen -G "${HERMES_JARS_DIR}/${jar}*.jar" > /dev/null \
    || die "${jar}*.jar is missing in ./artifacts/spark-jars - run ./scripts/sync-spark-jars.sh (see artifacts/spark-jars/README.md)"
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
  echo "WARN: config/spark/spark-defaults.local.conf not found - CatalogRegister Keycloak auth is unconfigured" \
       "(cp config/spark/spark-defaults.local.conf.example config/spark/spark-defaults.local.conf)." >&2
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

# ---- Start & Supervise ---------------------------------------------------------------------------------------------
wait_for_port() {
  local port="$1" label="$2" timeout="${3:-30}" i
  for ((i = 0; i < timeout * 2; i++)); do
    if (exec 3<>/dev/tcp/127.0.0.1/"${port}") 2>/dev/null; then
      exec 3>&- 3<&-
      return 0
    fi
    sleep 0.5
  done
  die "${label} did not become ready on port ${port} within ${timeout}s"
}

wait_for_worker() {
  local timeout="${1:-30}" i resp
  for ((i = 0; i < timeout * 2; i++)); do
    pgrep -f 'org.apache.spark.deploy.worker.Worker' >/dev/null \
      || die "Spark Worker exited unexpectedly during startup"
    if exec 3<>/dev/tcp/127.0.0.1/8080 2>/dev/null; then
      printf 'GET /json/ HTTP/1.0\r\nHost: localhost\r\n\r\n' >&3
      resp="$(cat <&3 || true)"
      exec 3>&- 3<&-
      if [[ "$resp" == *'"aliveworkers" : 1'* || "$resp" == *'"aliveworkers":1'* ]]; then
        return 0
      fi
    fi
    sleep 0.5
  done
  die "Spark Worker did not register with Master within ${timeout}s"
}

CONNECT_PID=""
shutdown_spark() {
  if [ -n "${CONNECT_PID}" ] && kill -0 "${CONNECT_PID}" 2>/dev/null; then
    kill -TERM "${CONNECT_PID}" 2>/dev/null || true
    wait "${CONNECT_PID}" 2>/dev/null || true
  fi
  stop-worker.sh >/dev/null 2>&1 || true
  stop-master.sh >/dev/null 2>&1 || true
}
trap 'shutdown_spark; exit 0' TERM INT

start-master.sh
wait_for_port 7077 "Spark Master" 30
wait_for_port 8080 "Spark Master UI" 30

# The worker offers exactly what the single Connect executor needs
start-worker.sh --cores "${SPARK_EXECUTOR_CORES}" --memory "${SPARK_EXECUTOR_MEMORY}" "${MASTER_URL}"
wait_for_worker 30

# Spark Connect runs alongside a lightweight watchdog so Master/Worker crashes don't leave the container "Up" forever.
# spark-submit sizes Connect like a daemon (SPARK_DAEMON_MEMORY wins over --driver-memory), so drop it first.
unset SPARK_DAEMON_MEMORY
spark-submit \
  --class org.apache.spark.sql.connect.service.SparkConnectServer \
  --name "Spark Connect server" \
  --master "${MASTER_URL}" \
  --driver-memory "${SPARK_DRIVER_MEMORY}" \
  --conf "spark.executor.memory=${SPARK_EXECUTOR_MEMORY}" \
  --conf "spark.executor.cores=${SPARK_EXECUTOR_CORES}" \
  --conf "spark.cores.max=${SPARK_EXECUTOR_CORES}" \
  --conf spark.plugins.defaultList=com.dataphion.spark.policy.jdbc.JdbcDialectPlugin &
CONNECT_PID=$!

while true; do
  if ! kill -0 "${CONNECT_PID}" 2>/dev/null; then
    rc=0
    wait "${CONNECT_PID}" || rc=$?
    echo "ERROR: Spark Connect server exited (code ${rc}); stopping Master and Worker." >&2
    shutdown_spark
    exit "${rc:-1}"
  fi
  if ! pgrep -f 'org.apache.spark.deploy.master.Master' >/dev/null; then
    echo "ERROR: Spark Master process died unexpectedly; stopping container." >&2
    shutdown_spark
    exit 1
  fi
  if ! pgrep -f 'org.apache.spark.deploy.worker.Worker' >/dev/null; then
    echo "ERROR: Spark Worker process died unexpectedly; stopping container." >&2
    shutdown_spark
    exit 1
  fi
  sleep 5 &
  wait $! || true
done
