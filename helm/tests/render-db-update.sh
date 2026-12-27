#!/usr/bin/env bash
# Copyright (c) 2026 Roland T. Lichti
# SPDX-License-Identifier: Apache-2.0
# Rendering checks for the db-update job (dbUpdate): its hook, the order of the cluster, the Database resource, the job,
# and the application, and the init container that waits for the database. The script of the init container
# (files/wait-for-database.sh) runs against a stub of psql.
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
  helm template upd-test "$chart" --namespace torganized-play \
    --set fullnameOverride=upd-test \
    --set nameOverride=upd-test-app \
    --set component=web \
    --set dbUpdate.image.repository=quay.io/example/db-updater \
    "$@" > "$out"
}

# Everything that takes part in the order: the cluster of this chart, an extension, messaging, scaling, and the Ingress.
cluster=(--set dbUpdate.enabled=true --set postgres.enabled=true --set postgres.fullnameOverride=upd-test-db)
extension=(--set 'postgres.extensions[0].name=vector' --set 'postgres.extensions[0].schema=extensions')
all=("${cluster[@]}" --set autoscaling.enabled=true --set ingress.enabled=true --set messaging.enabled=true \
  --set messaging.vhost=torganized-play)

cat > "$work/lib.py" <<'PY'
import sys, yaml
docs = [d for d in yaml.safe_load_all(open(sys.argv[1])) if d]
WAVE = "argocd.argoproj.io/sync-wave"
def find(kind, name):
    return next(d for d in docs if d["kind"] == kind and d["metadata"]["name"] == name)
def annotations(doc):
    return doc["metadata"].get("annotations") or {}
def wave(kind, name):
    return annotations(find(kind, name)).get(WAVE)
def job():
    return find("Job", "upd-test-db-update")
def pod():
    return job()["spec"]["template"]["spec"]
def wait():
    return next(c for c in pod()["initContainers"] if c["name"] == "wait-for-database")
APPLICATION = [("Deployment", "upd-test"), ("HorizontalPodAutoscaler", "upd-test"), ("Ingress", "upd-test"),
               ("ExternalSecret", "upd-test-jdbc"), ("ExternalSecret", "upd-test-messaging")]
PY

check() {
  local message="$1" out="$2"
  { cat "$work/lib.py"; cat; } > "$work/check.py"
  python3 "$work/check.py" "$out" "$chart/files/wait-for-database.sh" || fail "$message"
}

# Off by default: no job and no sync waves of the application, also with a cluster.
render "$work/off.yaml" "${all[@]}" --set dbUpdate.enabled=false
check "Without dbUpdate.enabled there must be neither a job nor a sync wave" "$work/off.yaml" <<'PY'
assert not [d for d in docs if d["metadata"]["name"] == "upd-test-db-update"]
assert [wave(*r) for r in APPLICATION] == [None] * 5
PY

# The cluster of this chart: cluster (0), Database (1), job (2), application (3).
render "$work/cluster.yaml" "${all[@]}" "${extension[@]}"
check "The job must run after the cluster and the Database resource and before the application" "$work/cluster.yaml" <<'PY'
assert wave("Cluster", "upd-test-db") is None
assert wave("Database", "upd-test-db-app-extensions") == "1"
assert annotations(job()) == {
    "argocd.argoproj.io/hook": "Sync", "argocd.argoproj.io/hook-delete-policy": "BeforeHookCreation", WAVE: "2",
    "helm.sh/hook": "post-install,pre-upgrade", "helm.sh/hook-delete-policy": "before-hook-creation"}, annotations(job())
assert [wave(*r) for r in APPLICATION] == ["3"] * 5, [wave(*r) for r in APPLICATION]
# Nothing else gets a wave: the job must not wait for something that needs the job.
assert sorted((d["kind"], d["metadata"]["name"]) for d in docs if WAVE in annotations(d)) == sorted(
    APPLICATION + [("Database", "upd-test-db-app-extensions"), ("Job", "upd-test-db-update")])
# The waves are annotations of the resources, not of the pods: they restart nothing.
assert WAVE not in (find("Deployment", "upd-test")["spec"]["template"]["metadata"].get("annotations") or {})
PY

# The rendered cluster does not depend on the job.
python3 - "$work/off.yaml" "$work/cluster.yaml" <<'PY' || fail "dbUpdate must not change the Cluster resource"
import sys, yaml
a, b = ([d for d in yaml.safe_load_all(open(p)) if d and d["kind"] == "Cluster"] for p in sys.argv[1:])
assert len(a) == 1 and a == b
PY

# The waves follow postgres.extensionsSyncWave and dbUpdate.syncWave.
render "$work/moved.yaml" "${all[@]}" "${extension[@]}" --set postgres.extensionsSyncWave=4
check "The default wave must follow postgres.extensionsSyncWave" "$work/moved.yaml" <<'PY'
assert wave("Job", "upd-test-db-update") == "5" and [wave(*r) for r in APPLICATION] == ["6"] * 5
PY
render "$work/explicit.yaml" "${all[@]}" --set dbUpdate.syncWave=7
check "The application must follow dbUpdate.syncWave" "$work/explicit.yaml" <<'PY'
assert wave("Job", "upd-test-db-update") == "7" and [wave(*r) for r in APPLICATION] == ["8"] * 5
PY

# A wave in ingress.annotations wins, and no annotation appears twice.
render "$work/ingress.yaml" "${all[@]}" --set-string 'ingress.annotations.argocd\.argoproj\.io/sync-wave=9'
check "The sync wave of ingress.annotations must win" "$work/ingress.yaml" <<'PY'
assert wave("Ingress", "upd-test") == "9"
PY
test "$(grep -c 'sync-wave: "\?9' "$work/ingress.yaml")" -eq 1 || fail "The Ingress must have one sync wave"

# A database outside of the release: PreSync without waves, and the Helm hook before the installation.
render "$work/external.yaml" --set dbUpdate.enabled=true --set autoscaling.enabled=true --set ingress.enabled=true
check "An external database needs a PreSync hook without waves" "$work/external.yaml" <<'PY'
assert annotations(job())["argocd.argoproj.io/hook"] == "PreSync"
assert annotations(job())["helm.sh/hook"] == "pre-install,pre-upgrade"
assert not [d for d in docs if WAVE in annotations(d)]
assert {e["valueFrom"]["secretKeyRef"]["name"] for e in wait()["env"] if "valueFrom" in e} == {"upd-test-app"}
PY
render "$work/external-sync.yaml" --set dbUpdate.enabled=true --set dbUpdate.hook=Sync
check "Also with an external database, a Sync hook runs before the application" "$work/external-sync.yaml" <<'PY'
assert WAVE not in annotations(job()) and wave("Deployment", "upd-test") == "1"
PY

# PreSync stays possible for an existing cluster of this chart, without waves of the application.
render "$work/presync.yaml" "${all[@]}" --set dbUpdate.hook=PreSync
check "dbUpdate.hook PreSync must be passed on" "$work/presync.yaml" <<'PY'
assert annotations(job())["argocd.argoproj.io/hook"] == "PreSync"
assert not [d for d in docs if WAVE in annotations(d)]
PY

# The init container: same credentials as the update, no more rights, bounded, and only /tmp is writable.
render "$work/wait.yaml" "${cluster[@]}"
check "The init container differs from the expectation" "$work/wait.yaml" <<'PY'
container, update = wait(), pod()["containers"][0]
script = container["command"].pop()
assert container["command"] == ["/bin/sh", "-c"]
assert script.strip() == open(sys.argv[2]).read().strip()
def reference(key):
    return {"valueFrom": {"secretKeyRef": {"name": "upd-test-db-app", "key": key}}}
credentials = [{"name": "SPRING_DATASOURCE_URL", **reference("jdbc-uri")},
               {"name": "SPRING_DATASOURCE_USERNAME", **reference("username")},
               {"name": "SPRING_DATASOURCE_PASSWORD", **reference("password")}]
assert update["env"][:3] == credentials, update["env"]
assert container["env"] == credentials + [{"name": "REQUIRE_AUTH", "value": "scram-sha-256"},
                                          {"name": "WAIT_TIMEOUT_SECONDS", "value": "300"},
                                          {"name": "WAIT_INTERVAL_SECONDS", "value": "5"}], container["env"]
assert container["image"] == "ghcr.io/cloudnative-pg/postgresql:19.0-minimal-trixie"
assert container["securityContext"] == update["securityContext"] == {
    "capabilities": {"drop": ["ALL"]}, "readOnlyRootFilesystem": True, "allowPrivilegeEscalation": False}
assert container["volumeMounts"] == [{"name": "tmp", "mountPath": "/tmp"}]
assert container["terminationMessagePolicy"] == "FallbackToLogsOnError"
assert pod()["securityContext"]["runAsNonRoot"] is True
assert "superuser" not in str(container["env"])
PY

# The wait can be switched off, and its settings are passed on.
render "$work/no-wait.yaml" "${cluster[@]}" --set dbUpdate.waitForDatabase.enabled=false
check "dbUpdate.waitForDatabase.enabled: false must remove the init container" "$work/no-wait.yaml" <<'PY'
assert "initContainers" not in pod()
PY
render "$work/settings.yaml" "${cluster[@]}" --set dbUpdate.waitForDatabase.timeoutSeconds=3600 \
  --set dbUpdate.waitForDatabase.intervalSeconds=30 --set dbUpdate.activeDeadlineSeconds=9000 \
  --set dbUpdate.waitForDatabase.image=quay.io/example/psql:1 --set dbUpdate.waitForDatabase.imagePullPolicy=Always
check "The settings of dbUpdate.waitForDatabase must be passed on" "$work/settings.yaml" <<'PY'
assert wait()["image"] == "quay.io/example/psql:1" and wait()["imagePullPolicy"] == "Always"
assert {e["name"]: e.get("value") for e in wait()["env"]}["WAIT_TIMEOUT_SECONDS"] == "3600"
assert {e["name"]: e.get("value") for e in wait()["env"]}["WAIT_INTERVAL_SECONDS"] == "30"
assert job()["spec"]["activeDeadlineSeconds"] == 9000
PY

# TLS: both containers get the same settings and the CA, and no container gets the private key of the CA.
render "$work/tls.yaml" "${cluster[@]}" --set dbUpdate.database.sslMode=verify-full \
  --set dbUpdate.database.caSecretName=upd-test-db-ca --set 'dbUpdate.waitForDatabase.requireAuth=scram-sha-256\,md5'
check "Both containers must get the TLS settings and the CA" "$work/tls.yaml" <<'PY'
update = pod()["containers"][0]
waiting, updating = ({e["name"]: e.get("value") for e in c["env"]} for c in (wait(), update))
assert (waiting["DB_SSLMODE"], waiting["DB_SSLROOTCERT"]) == ("verify-full", "/etc/database-ca/ca.crt"), waiting
assert waiting["REQUIRE_AUTH"] == "scram-sha-256,md5"
prefix = "SPRING_DATASOURCE_HIKARI_DATASOURCEPROPERTIES_"
assert (updating[prefix + "SSLMODE"], updating[prefix + "SSLROOTCERT"]) == ("verify-full", "/etc/database-ca/ca.crt")
mount = {"name": "database-ca", "mountPath": "/etc/database-ca", "readOnly": True}
assert mount in wait()["volumeMounts"] and mount in update["volumeMounts"]
assert next(v for v in pod()["volumes"] if v["name"] == "database-ca")["secret"] == {
    "secretName": "upd-test-db-ca", "items": [{"key": "ca.crt", "path": "ca.crt"}]}
PY
render "$work/require.yaml" "${cluster[@]}" --set dbUpdate.database.sslMode=require
check "The sslmode require needs no CA" "$work/require.yaml" <<'PY'
assert {e["name"]: e.get("value") for e in wait()["env"]}["DB_SSLMODE"] == "require"
assert "database-ca" not in str(pod()) and "SSLROOTCERT" not in str(pod()["containers"][0]["env"] + wait()["env"])
PY
check "Without TLS settings, the db-updater keeps the defaults of the driver" "$work/wait.yaml" <<'PY'
assert "DATASOURCEPROPERTIES" not in str(pod()) and "database-ca" not in str(pod())
PY

# The query for the extensions: only wanted extensions, quoted values, and only for the cluster of this release.
render "$work/sql.yaml" "${cluster[@]}" "${extension[@]}" --set 'postgres.extensions[0].version=0.8.0' \
  --set 'postgres.extensions[1].name=pg_trgm' --set 'postgres.extensions[1].schema=more' \
  --set "postgres.extensions[1].version=1'6" \
  --set 'postgres.extensions[2].name=old' --set 'postgres.extensions[2].ensure=absent'
check "The query for the extensions differs from the expectation" "$work/sql.yaml" <<'PY'
sql = {e["name"]: e.get("value") for e in wait()["env"]}["MISSING_EXTENSIONS_SQL"]
assert "VALUES ('vector', 'extensions', '0.8.0'), ('pg_trgm', 'more', '1''6'))" in sql, sql
assert "'old'" not in sql, sql
PY
render "$work/other-secret.yaml" "${cluster[@]}" "${extension[@]}" --set dbUpdate.database.secretName=other
check "Another Secret names another database: no query for the extensions" "$work/other-secret.yaml" <<'PY'
assert "MISSING_EXTENSIONS_SQL" not in {e["name"] for e in wait()["env"]}
assert {e["valueFrom"]["secretKeyRef"]["name"] for e in wait()["env"] if "valueFrom" in e} == {"other"}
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
reject 'dbUpdate.hook must be "", "PreSync", or "Sync", not "PostSync"' "${cluster[@]}" --set dbUpdate.hook=PostSync
reject 'dbUpdate.hook PreSync does not work with postgres.extensions' "${cluster[@]}" "${extension[@]}" \
  --set dbUpdate.hook=PreSync
reject 'dbUpdate.syncWave 0 must be higher than 0' "${cluster[@]}" --set dbUpdate.syncWave=0
reject 'dbUpdate.syncWave 1 must be higher than 1' "${cluster[@]}" "${extension[@]}" --set dbUpdate.syncWave=1
reject 'dbUpdate.syncWave must be an integer, not "late"' "${cluster[@]}" --set dbUpdate.syncWave=late
reject 'postgres.extensionsSyncWave must be an integer, not "late"' "${cluster[@]}" \
  --set postgres.extensionsSyncWave=late
reject 'dbUpdate.activeDeadlineSeconds (600) must be higher than 600' "${cluster[@]}" \
  --set dbUpdate.activeDeadlineSeconds=600
reject 'must be at least 1' "${cluster[@]}" --set dbUpdate.waitForDatabase.timeoutSeconds=0
reject 'must be at least 1' "${cluster[@]}" --set dbUpdate.waitForDatabase.intervalSeconds=0
reject 'dbUpdate.database.sslMode "strict" is unknown' "${cluster[@]}" --set dbUpdate.database.sslMode=strict
reject 'dbUpdate.database.sslMode verify-ca needs dbUpdate.database.caSecretName' "${cluster[@]}" \
  --set dbUpdate.database.sslMode=verify-ca
reject 'dbUpdate.waitForDatabase.requireAuth must be' "${cluster[@]}" --set dbUpdate.waitForDatabase.requireAuth=password
reject 'dbUpdate.waitForDatabase.requireAuth must be' "${cluster[@]}" --set dbUpdate.waitForDatabase.requireAuth=
reject 'dbUpdate.env must not set SPRING_DATASOURCE_URL' "${cluster[@]}" \
  --set 'dbUpdate.env[0].name=SPRING_DATASOURCE_URL' --set 'dbUpdate.env[0].value=jdbc:postgresql://other/app'
reject 'dbUpdate.env must not set SPRING_DATASOURCE_HIKARI_DATASOURCEPROPERTIES_SSLMODE' "${cluster[@]}" \
  --set 'dbUpdate.env[0].name=SPRING_DATASOURCE_HIKARI_DATASOURCEPROPERTIES_SSLMODE' --set 'dbUpdate.env[0].value=require'
reject 'dbUpdate.waitForDatabase.image is required' "${cluster[@]}" --set dbUpdate.waitForDatabase.image=

# The script against a stub of psql that answers with the lines of a file, one per call: "ok", "missing <text>",
# "error <text>", or "hang".
mkdir "$work/bin"
cat > "$work/bin/psql" <<'SH'
#!/bin/sh
if [ "$1" = "--version" ]; then echo "psql (PostgreSQL) ${STUB_VERSION:-19.0 (Debian 19.0-2)}"; exit 0; fi
echo "$PGSSLMODE ${PGSSLROOTCERT:--} $PGCHANNELBINDING $PGREQUIREAUTH" >> "$STUB/tls"
echo "$PGUSER $PGPASSWORD $PGTARGETSESSIONATTRS $*" >> "$STUB/calls"
answer="$(sed -n "$(wc -l < "$STUB/calls")p" "$STUB/answers")"
case "$answer" in
  ok) echo "WARNING: noise on stderr" >&2 ;;
  missing*) echo "${answer#missing }" ;;
  error*) echo "${answer#error }" >&2; exit 2 ;;
  hang) exit 124 ;;
esac
SH
chmod +x "$work/bin/psql"

run_wait() {
  printf '%s\n' "$1" > "$work/answers"
  : > "$work/calls"
  : > "$work/tls"
  local status=0
  PATH="$work/bin:$PATH" STUB="$work" SPRING_DATASOURCE_USERNAME=app SPRING_DATASOURCE_PASSWORD='s3cret$x' \
    SPRING_DATASOURCE_URL="${2:-jdbc:postgresql://db-rw.ns:5432/app?password=s3cret&user=app}" \
    DB_SSLMODE="${3:-}" DB_SSLROOTCERT="${4:-}" REQUIRE_AUTH=scram-sha-256 WAIT_TIMEOUT_SECONDS=3 WAIT_INTERVAL_SECONDS=1 \
    sh "$chart/files/wait-for-database.sh" > "$work/log" 2>&1 || status=$?
  if grep -qE 's3cret|db-rw' "$work/log"; then fail "The log must not contain values of the URL"; fi
  return "$status"
}

run_wait ok || fail "The script must succeed when the database answers: $(cat "$work/log")"
grep -q '^app s3cret$x read-write .* -d postgresql://db-rw.ns:5432/app ' "$work/calls" \
  || fail "psql must get the account, the primary, and the URL without parameters: $(cat "$work/calls")"
run_wait $'error connection refused\nok' || fail "The script must wait for the server: $(cat "$work/log")"
grep -q 'Not ready after .* s: connection refused' "$work/log" || fail "The log must name the reason"
run_wait $'missing vector in schema extensions\nok' || fail "The script must wait for the extensions"
grep -q 'has not created these extensions yet: vector in schema extensions' "$work/log" \
  || fail "The log must name the missing extensions"

status=0
run_wait $'hang\nerror refused\nerror refused\nerror refused\nerror refused' || status=$?
test "$status" -eq 1 || fail "The script must give up with exit code 1, not $status"
grep -q 'no answer within 15 s' "$work/log" || fail "The log must name a server that does not answer"
grep -q 'ERROR: the database is not ready after .* Last reason: refused' "$work/log" \
  || fail "The last line must name the reason: $(cat "$work/log")"

status=0
run_wait ok jdbc:mysql://db:3306/app || status=$?
test "$status" -eq 2 || fail "Another database must end with exit code 2, not $status"
test ! -s "$work/calls" || fail "Another database must not be contacted"

# The TLS parameters of the JDBC URL reach psql with the meaning that they have for the JDBC driver.
url="jdbc:postgresql://db-rw.ns:5432/app"
touch "$work/ca.crt"
encoded="$(printf '%s' "$work/ca.crt" | sed 's,/,%2F,g')"
tls() {
  local expected="$1"
  shift
  run_wait ok "$@" || fail "The script must accept $*: $(cat "$work/log")"
  test "$(cat "$work/tls")" = "$expected scram-sha-256" || fail "TLS settings for $*: $(cat "$work/tls"), not $expected"
}
tls "prefer - prefer" "$url"
tls "prefer - prefer" "$url?password=s3cret&ssl=false"
tls "require - prefer" "$url?user=app&sslmode=require&password=s3cret"
tls "require - prefer" "$url?sslmode=disable&sslmode=REQUIRE"
tls "verify-full $work/ca.crt prefer" "$url?ssl=true&sslrootcert=$work/ca.crt"
tls "verify-full $work/ca.crt prefer" "$url?ssl&sslrootcert=$encoded"
tls "verify-ca $work/ca.crt require" "$url?sslmode=verify-ca&ssl=true&sslrootcert=$encoded&channelBinding=require"
tls "disable - prefer" "$url?sslmode=disable&sslrootcert=/missing"
# The settings of the chart, and the URL that wins over them.
tls "verify-full $work/ca.crt prefer" "$url?password=s3cret" verify-full "$work/ca.crt"
tls "require - prefer" "$url?sslmode=require" verify-ca
tls "verify-full $work/ca.crt prefer" "$url?ssl=true" "" "$work/ca.crt"

# A setting that the script cannot honour ends it before the first connection.
refused() {
  local status=0
  run_wait ok "$@" || status=$?
  test "$status" -eq 2 || fail "The script must refuse $* with exit code 2, not $status"
  test ! -s "$work/calls" || fail "The script must not connect with $*"
  grep -q '^ERROR: ' "$work/log" || fail "The script must name the reason for refusing $*"
}
for parameters in sslmode=strict sslmode= ssl=maybe ssl=true sslmode=verify-ca \
    "ssl=true&sslrootcert=/missing/ca.crt" "sslmode=prefer&sslrootcert=/missing/ca.crt" sslrootcert=ca.crt \
    "sslrootcert=%2Fa%20b" channelBinding=always sslcert=/tls.crt sslkey=/tls.key sslfactory=x.NonValidatingFactory \
    sslNegotiation=direct SSLMODE=require gssEncMode=require requireAuth=md5 service=other PGHOST=other; do
  refused "$url?user=app&$parameters"
done
refused "jdbc:postgresql://app:s3cret@db-rw.ns:5432/app"
refused "$url" verify-full
refused "$url" verify-full /missing/ca.crt
STUB_VERSION=15.4 refused "$url"
grep -q 'needs psql 16 or newer' "$work/log" || fail "An old psql ignores PGREQUIREAUTH and must be refused"

echo "render-db-update: OK"
