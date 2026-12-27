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
      schema: more_extensions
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
    # The schemas belong to postgres: the application role gets USAGE, and its CREATE is revoked.
    "schemas": [
        {"name": name, "owner": "postgres", "ensure": "present",
         "permissions": {"usage": [{"name": "app", "type": "grant"}], "create": [{"name": "app", "type": "revoke"}]}}
        for name in ("extensions", "more_extensions")],
    "extensions": [
        {"name": "vector", "ensure": "present", "version": "0.8.0", "schema": "extensions"},
        {"name": "postgis", "ensure": "present", "schema": "extensions"},
        {"name": "pg_trgm", "ensure": "present", "schema": "more_extensions"},
        {"name": "old_extension", "ensure": "absent", "schema": "old_schema"}]}, database["spec"]
# The database itself is never dropped or recreated: no "ensure" at the top and the reclaim policy retains it.
assert "ensure" not in database["spec"], database["spec"]
PY

# The default wave and a custom database and owner.
render "$work/default-wave.yaml" --set 'postgres.extensions[0].name=vector' --set 'postgres.extensions[0].schema=ext' \
  --set postgres.cluster.initdb.database=dcis --set postgres.cluster.initdb.owner=dcis_owner
python3 - "$work/default-wave.yaml" <<'PY' || fail "The Database resource must follow the initdb database and owner"
import sys, yaml
docs = [d for d in yaml.safe_load_all(open(sys.argv[1])) if d]
database = next(d for d in docs if d["kind"] == "Database")
assert database["metadata"]["annotations"]["argocd.argoproj.io/sync-wave"] == "1", database["metadata"]
assert database["spec"]["name"] == "dcis" and database["spec"]["owner"] == "dcis_owner", database["spec"]
assert database["spec"]["schemas"][0]["owner"] == "postgres", database["spec"]
assert database["spec"]["schemas"][0]["permissions"]["usage"] == [{"name": "dcis_owner", "type": "grant"}], database["spec"]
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
python3 - "$work/nowave.yaml" <<'PY' || fail "Without dbUpdate.syncWave, the job must follow the Database resource"
import sys, yaml
docs = [d for d in yaml.safe_load_all(open(sys.argv[1])) if d]
job = next(d for d in docs if d["kind"] == "Job" and d["metadata"]["name"] == "ext-test-db-update")
assert job["metadata"]["annotations"]["argocd.argoproj.io/sync-wave"] == "2", job["metadata"]
PY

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
reject 'is no extension name' --set 'postgres.extensions[0].name=bad name' --set 'postgres.extensions[0].schema=extensions'
reject 'is used twice in postgres.extensions' --set 'postgres.extensions[0].name=vector' \
  --set 'postgres.extensions[0].schema=extensions' --set 'postgres.extensions[1].name=vector' \
  --set 'postgres.extensions[1].schema=extensions'
reject 'postgres.extensions[0].ensure "maybe" is unknown' --set 'postgres.extensions[0].name=vector' \
  --set 'postgres.extensions[0].schema=extensions' --set 'postgres.extensions[0].ensure=maybe'
reject 'must be a lowercase SQL identifier' --set 'postgres.extensions[0].name=vector' \
  --set 'postgres.extensions[0].schema=Bad-Schema'

# The schema of an extension must not let the application plant objects that a superuser runs: no schema (the operator
# would use "public", which the database owner may write), "public", the schema named like the role, a Liquibase schema
# of the db-update job, and a schema from postgres.applicationSchemas are rejected.
reject 'postgres.extensions[0].schema is required (extension "vector")' --set 'postgres.extensions[0].name=vector'
reject 'schema "public" is not allowed' --set 'postgres.extensions[0].name=vector' \
  --set 'postgres.extensions[0].schema=public'
reject 'belongs to the application' --set 'postgres.extensions[0].name=vector' --set 'postgres.extensions[0].schema=app'
reject 'belongs to the application' --set 'postgres.extensions[0].name=vector' \
  --set 'postgres.extensions[0].schema=dcis' --set dbUpdate.enabled=true --set dbUpdate.image.repository=x \
  --set 'dbUpdate.env[0].name=LIQUIBASE_DEFAULT_SCHEMA' --set 'dbUpdate.env[0].value=dcis'
reject 'belongs to the application' --set 'postgres.extensions[0].name=vector' \
  --set 'postgres.extensions[0].schema=codex' --set 'postgres.applicationSchemas[0]=codex'
# Removing an extension needs no schema.
render "$work/absent.yaml" --set 'postgres.extensions[0].name=vector' --set 'postgres.extensions[0].ensure=absent'
if grep -q 'schemas:' "$work/absent.yaml"; then fail "An absent extension must not create a schema"; fi
# A schema that no application uses is fine, also next to a Liquibase schema.
render "$work/other.yaml" --set 'postgres.extensions[0].name=vector' --set 'postgres.extensions[0].schema=extensions' \
  --set dbUpdate.enabled=true --set dbUpdate.image.repository=x \
  --set 'dbUpdate.env[0].name=LIQUIBASE_DEFAULT_SCHEMA' --set 'dbUpdate.env[0].value=dcis'

echo "PostgreSQL extensions render successfully"
