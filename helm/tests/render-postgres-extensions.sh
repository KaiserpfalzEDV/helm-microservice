#!/usr/bin/env bash
# Copyright (c) 2026 Roland T. Lichti
# SPDX-License-Identifier: Apache-2.0
# Rendering checks for the application account without superuser rights, postgres.extensions (CloudNativePG Database
# resource), and the sync wave of the db-update job.
set -euo pipefail

chart="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

fail() {
  echo "$1" >&2
  exit 1
}

render() {
  local out="$1"
  shift
  helm template ext-test "$chart" --namespace torganized-play \
    --set fullnameOverride=ext-test \
    --set nameOverride=ext-test-app \
    --set component=web \
    --set postgres.enabled=true \
    --set postgres.fullnameOverride=ext-test-db \
    "$@" > "$out"
}

# The default: no superuser grant, no superuser access, no Database resource.
render "$work/default.yaml"
python3 - "$work/default.yaml" <<'PY' || fail "The default cluster must have no superuser account and no Database resource"
import sys, yaml
docs = [d for d in yaml.safe_load_all(open(sys.argv[1])) if d]
cluster = next(d for d in docs if d["kind"] == "Cluster")
assert cluster["spec"]["enableSuperuserAccess"] is False, cluster["spec"]
initdb = cluster["spec"]["bootstrap"]["initdb"]
assert initdb["owner"] == "app" and initdb["database"] == "app", initdb
assert not initdb.get("postInitApplicationSQL"), initdb
assert "SUPERUSER ".upper() not in yaml.safe_dump(initdb).upper().replace("NOSUPERUSER", ""), initdb
assert not [d for d in docs if d["kind"] == "Database"], "Database"
# Nothing of the chart reads the superuser Secret.
assert not [d["kind"] + "/" + d["metadata"]["name"] for d in docs
            if d["kind"] != "Cluster" and "-superuser" in yaml.safe_dump(d) and "console" not in d["metadata"]["name"]]
PY

# The superuser account can be switched on again.
render "$work/superuser.yaml" --set postgres.cluster.enableSuperuserAccess=true
grep -qF 'enableSuperuserAccess: true' "$work/superuser.yaml" || fail "postgres.cluster.enableSuperuserAccess must be passed on"

# Extensions: the Database resource of the existing database, with the schema of the extension.
cat > "$work/values.yaml" <<'YAML'
postgres:
  extensionsSyncWave: "2"
  extensions:
    - name: vector
      schema: extensions
      version: "0.8.0"
    - name: postgis
      schema: extensions
    - name: pg_trgm
    - name: bloom
      schema: public
    - name: old_extension
      schema: old_schema
      ensure: absent
YAML
render "$work/ext.yaml" -f "$work/values.yaml"
python3 - "$work/ext.yaml" <<'PY' || fail "The Database resource differs from the expectation"
import sys, yaml
docs = [d for d in yaml.safe_load_all(open(sys.argv[1])) if d]
databases = [d for d in docs if d["kind"] == "Database"]
assert len(databases) == 1, databases
database = databases[0]
assert database["apiVersion"] == "postgresql.cnpg.io/v1", database
assert database["metadata"]["name"] == "ext-test-db-app-extensions", database["metadata"]
assert database["metadata"]["namespace"] == "torganized-play", database["metadata"]
assert database["metadata"]["annotations"] == {"argocd.argoproj.io/sync-wave": "2"}, database["metadata"]
assert database["spec"] == {
    "name": "app", "owner": "app", "cluster": {"name": "ext-test-db"}, "databaseReclaimPolicy": "retain",
    "schemas": [{"name": "extensions", "owner": "app", "ensure": "present"}],
    "extensions": [
        {"name": "vector", "ensure": "present", "version": "0.8.0", "schema": "extensions"},
        {"name": "postgis", "ensure": "present", "schema": "extensions"},
        {"name": "pg_trgm", "ensure": "present"},
        {"name": "bloom", "ensure": "present", "schema": "public"},
        {"name": "old_extension", "ensure": "absent", "schema": "old_schema"}]}, database["spec"]
# The database itself is never dropped or recreated: no "ensure" at the top and the reclaim policy retains it.
assert "ensure" not in database["spec"], database["spec"]
PY

# The default wave and a custom database and owner.
render "$work/default-wave.yaml" --set 'postgres.extensions[0].name=vector' \
  --set postgres.cluster.initdb.database=dcis --set postgres.cluster.initdb.owner=dcis_owner
python3 - "$work/default-wave.yaml" <<'PY' || fail "The Database resource must follow the initdb database and owner"
import sys, yaml
docs = [d for d in yaml.safe_load_all(open(sys.argv[1])) if d]
database = next(d for d in docs if d["kind"] == "Database")
assert database["metadata"]["annotations"]["argocd.argoproj.io/sync-wave"] == "1", database["metadata"]
assert database["spec"]["name"] == "dcis" and database["spec"]["owner"] == "dcis_owner", database["spec"]
assert "schemas" not in database["spec"], database["spec"]
PY

# The db-update job may run in a later sync wave.
render "$work/wave.yaml" --set dbUpdate.enabled=true --set dbUpdate.image.repository=quay.io/example/db-updater \
  --set dbUpdate.hook=Sync --set dbUpdate.syncWave=3
python3 - "$work/wave.yaml" <<'PY' || fail "dbUpdate.syncWave must become an annotation of the job"
import sys, yaml
docs = [d for d in yaml.safe_load_all(open(sys.argv[1])) if d]
job = next(d for d in docs if d["kind"] == "Job" and d["metadata"]["name"] == "ext-test-db-update")
assert job["metadata"]["annotations"]["argocd.argoproj.io/sync-wave"] == "3", job["metadata"]
assert job["metadata"]["annotations"]["argocd.argoproj.io/hook"] == "Sync", job["metadata"]
PY
render "$work/nowave.yaml" --set dbUpdate.enabled=true --set dbUpdate.image.repository=quay.io/example/db-updater
if grep -q 'sync-wave' <(awk '/name: ext-test-db-update$/{k=1} k' "$work/nowave.yaml" | sed -n '1,25p'); then fail "No sync wave without dbUpdate.syncWave"; fi

# Rejected values.
reject() {
  local message="$1"
  shift
  if render "$work/invalid.yaml" "$@" 2> "$work/error.txt"; then
    fail "Rendering must fail: $message"
  fi
  grep -qF -- "$message" "$work/error.txt" || fail "Error lacks '$message': $(cat "$work/error.txt")"
}
reject 'postgres.extensions[0].name is required' --set 'postgres.extensions[0].schema=extensions'
reject 'is no extension name' --set 'postgres.extensions[0].name=bad name'
reject 'is used twice in postgres.extensions' --set 'postgres.extensions[0].name=vector' --set 'postgres.extensions[1].name=vector'
reject 'postgres.extensions[0].ensure "maybe" is unknown' --set 'postgres.extensions[0].name=vector' \
  --set 'postgres.extensions[0].ensure=maybe'
reject 'must be a lowercase SQL identifier' --set 'postgres.extensions[0].name=vector' \
  --set 'postgres.extensions[0].schema=Bad-Schema'

echo "PostgreSQL extensions render successfully"
