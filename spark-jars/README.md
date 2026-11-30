# spark-jars (local lakehouse only)

Binary jars for `local-spark-lakehouse` are **not** committed. Place them here on your machine.

`apache/spark:4.0.0` runs **Java 17**, so Hermes plugins must be compiled with release 17
(`catalog-register` defaults to 21 in spark-cluster — override on the CLI).

```bash
# From spark-cluster (Hermes plugins + verified lib jars)
cd ../spark-cluster
scripts/build-jars.sh build/jars -Dmaven.compiler.release=17
cp build/jars/*.jar ../docker-utils/spark-jars/

# CatalogRegister Socket.IO deps (required; production image gets these via spark-cluster/scripts/dependencies.sh)
cd ../docker-utils/spark-jars
curl -fsSL -O https://repo1.maven.org/maven2/io/socket/socket.io-client/2.1.0/socket.io-client-2.1.0.jar
curl -fsSL -O https://repo1.maven.org/maven2/io/socket/engine.io-client/2.1.0/engine.io-client-2.1.0.jar
curl -fsSL -O https://repo1.maven.org/maven2/org/json/json/20250107/json-20250107.jar

# Other third-party connectors (Iceberg/Delta/Graph/S3/JDBC/etc.) as needed for lakehouse —
# versions match spark-cluster/scripts/dependencies.sh.
```

Required Hermes jars after the `merge-hermes-datalake` change:

- `hermes-datalake-1.0-SNAPSHOT.jar` (built from `plugins/datalake`, not vendored in `lib/`)
- `spark-catalog-register-1.0-SNAPSHOT.jar` (SharePoint / OneDrive / Google Drive registration)
- `user-access-1.0-SNAPSHOT.jar`

Then start `local-spark-lakehouse` from Docker Desktop, or:

```bash
cd ../docker-utils
docker compose up -d spark-lakehouse
```
