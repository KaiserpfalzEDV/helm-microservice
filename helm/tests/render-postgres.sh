#!/usr/bin/env bash
# Rendering checks for the network access and the alerts of the CloudNativePG cluster (postgres.enabled).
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
  helm template pg-test "$chart" --namespace torganized-play \
    --set fullnameOverride=pg-test \
    --set nameOverride=pg-test-app \
    --set component=web \
    --set partOf=pg-test-suite \
    --set postgres.enabled=true \
    --set postgres.fullnameOverride=pg-test-db \
    "$@" > "$out"
}

# Prints a JSON summary of the rendered PostgreSQL resources for the checks below.
summary() {
  python3 - "$1" <<'EOF'
import json, sys, yaml
docs = [d for d in yaml.safe_load_all(open(sys.argv[1])) if d]
out = {"cluster": None, "policy": None, "podmonitors": [], "rules": {}, "cnpg": [], "own": {}}
for d in docs:
    kind, name = d["kind"], d["metadata"]["name"]
    if kind == "Cluster":
        out["cluster"] = name
    if kind == "NetworkPolicy" and name == "pg-test-postgres":
        out["policy"] = d["spec"]
    if kind == "PodMonitor" and "redis" not in name:
        out["podmonitors"].append(name)
    if kind == "PrometheusRule":
        out["rules"][name] = [g["name"] for g in d["spec"]["groups"]]
        if name == "pg-test-postgres":
            out["cnpg"] = d["spec"]["groups"][0]["rules"]
            out["own"] = {r["alert"]: {"severity": r["labels"]["severity"], "for": r["for"],
                                       "expr": " ".join(r["expr"].split())} for r in d["spec"]["groups"][1]["rules"]}
print(json.dumps(out))
EOF
}

# Evaluates a Python expression against the summary ("s") and fails with the message when it is false. The
# expressions are literals of this script, never rendered or external input.
check() {
  python3 -c '
import json, sys
s = json.load(open(sys.argv[1]))
if not eval(sys.argv[2]):
    sys.exit(1)' "$1" "$2" || fail "$3"
}

# Peers of the ingress rule that admits the given port, as JSON.
peers() {
  python3 -c '
import json, sys
s = json.load(open(sys.argv[1]))
rules = [r for r in s["policy"]["ingress"] if any(p["port"] == int(sys.argv[2]) for p in r["ports"])]
print(json.dumps(rules))' "$1" "$2"
}

# Without postgres there is nothing.
helm template pg-test "$chart" --set fullnameOverride=pg-test > "$work/none.yaml"
if grep -q 'pg-test-postgres' "$work/none.yaml"; then
  fail "Without postgres.enabled there must be no PostgreSQL policy or alerts"
fi

# Defaults: the policy, no monitoring.
render "$work/default.yaml"
summary "$work/default.yaml" > "$work/default.json"
check "$work/default.json" 's["cluster"] == "pg-test-db"' "The test expects the cluster pg-test-db"
check "$work/default.json" 's["policy"]["podSelector"] == {"matchLabels": {"cnpg.io/cluster": "pg-test-db"}}' \
  "The policy must select the pods of the cluster"
check "$work/default.json" 's["policy"]["policyTypes"] == ["Ingress"]' \
  "The policy must restrict ingress only (the instance manager needs the Kubernetes API)"
check "$work/default.json" 'len(s["policy"]["ingress"]) == 2' "Without monitoring the policy has two rules"
check "$work/default.json" 's["podmonitors"] == [] and "pg-test-postgres" not in s["rules"]' \
  "Without monitoring there must be no PodMonitor or alerts"
app_peer='{"podSelector": {"matchLabels": {"app.kubernetes.io/name": "pg-test-app", "app.kubernetes.io/instance": "pg-test", "app.kubernetes.io/part-of": "pg-test-suite", "app.kubernetes.io/component": "web"}}}'
operator_peer='{"namespaceSelector": {"matchLabels": {"kubernetes.io/metadata.name": "cnpg-system"}}, "podSelector": {"matchLabels": {"app.kubernetes.io/name": "cloudnative-pg"}}}'
cluster_peer='{"podSelector": {"matchLabels": {"cnpg.io/cluster": "pg-test-db"}}}'
peers "$work/default.json" 5432 > "$work/5432.json"
python3 - "$work/5432.json" "$app_peer" "$operator_peer" "$cluster_peer" <<'EOF' || fail "Port 5432 must admit the application pods, the operator, and the cluster's pods only"
import json, sys
rules = json.load(open(sys.argv[1]))
peers = [p for r in rules for p in r["from"]]
expected = [json.loads(a) for a in sys.argv[2:]]
assert len(peers) == len(expected) and all(e in peers for e in expected), peers
EOF
peers "$work/default.json" 8000 > "$work/8000.json"
python3 - "$work/8000.json" "$operator_peer" "$cluster_peer" <<'EOF' || fail "Port 8000 must admit the operator and the cluster's pods only"
import json, sys
rules = json.load(open(sys.argv[1]))
peers = [p for r in rules for p in r["from"]]
expected = [json.loads(a) for a in sys.argv[2:]]
assert len(rules) == 1 and len(peers) == len(expected) and all(e in peers for e in expected), peers
assert sorted(p["port"] for p in rules[0]["ports"]) == [5432, 8000], rules[0]["ports"]
EOF
test "$(peers "$work/default.json" 9187)" = "[]" || fail "Without monitoring nobody may reach port 9187"

# The db-update job, extra clients, and switching the policy off.
render "$work/dbupdate.yaml" --set dbUpdate.enabled=true \
  --set 'cnpg.networkPolicy.extraClients[0].podSelector.matchLabels.app\.kubernetes\.io/name=pgadmin'
summary "$work/dbupdate.yaml" > "$work/dbupdate.json"
peers "$work/dbupdate.json" 5432 > "$work/5432-dbupdate.json"
python3 - "$work/5432-dbupdate.json" <<'EOF' || fail "Port 5432 must admit the db-update job and the extra clients"
import json, sys
peers = [p for r in json.load(open(sys.argv[1])) for p in r["from"]]
assert {"podSelector": {"matchLabels": {"app.kubernetes.io/name": "pg-test-db-update", "app.kubernetes.io/instance": "pg-test",
                                        "app.kubernetes.io/component": "db-update"}}} in peers, peers
assert {"podSelector": {"matchLabels": {"app.kubernetes.io/name": "pgadmin"}}} in peers, peers
EOF
render "$work/nopolicy.yaml" --set cnpg.networkPolicy.enabled=false
summary "$work/nopolicy.yaml" > "$work/nopolicy.json"
check "$work/nopolicy.json" 's["policy"] is None' "cnpg.networkPolicy.enabled=false must remove the policy"

# Monitoring: the subchart's PodMonitor, the metrics port only for the Prometheus pods, this chart's alerts.
monitored=(--set postgres.cluster.monitoring.enabled=true --set monitor.enabled=true)
render "$work/monitored.yaml" "${monitored[@]}"
summary "$work/monitored.yaml" > "$work/monitored.json"
check "$work/monitored.json" 's["podmonitors"] == ["pg-test-db-cluster-podmonitor"]' "Monitoring needs the subchart's PodMonitor"
check "$work/monitored.json" '"pg-test-db-alert-rules" not in s["rules"]' "The subchart's own PrometheusRule must stay off"
check "$work/monitored.json" 's["rules"]["pg-test-postgres"] == ["cloudnative-pg/pg-test-db", "pg-test-postgres"]' \
  "Missing the PrometheusRule pg-test-postgres"
peers "$work/monitored.json" 9187 > "$work/9187.json"
python3 - "$work/9187.json" <<'EOF' || fail "Port 9187 must admit the Prometheus pods of monitor.namespace only"
import json, sys
rules = json.load(open(sys.argv[1]))
assert len(rules) == 1 and [p["port"] for p in rules[0]["ports"]] == [9187], rules
assert rules[0]["from"] == [{"namespaceSelector": {"matchLabels": {"kubernetes.io/metadata.name": "monitoring"}},
                             "podSelector": {"matchLabels": {"app.kubernetes.io/name": "prometheus"}}}], rules[0]["from"]
EOF
if render "$work/subchart-rules.yaml" "${monitored[@]}" --set postgres.cluster.monitoring.prometheusRule.enabled=true \
  2> /dev/null; then
  fail "The subchart's own PrometheusRule must be rejected (the alerts would exist twice)"
fi

# CloudNativePG default alerts: without both HA alerts for one instance only. The HA alerts are this chart's own,
# with the pod selector of the cluster; the copies of the cluster chart never render them.
check "$work/monitored.json" 'not {"CNPGClusterHACritical", "CNPGClusterHAWarning"} & ({r["alert"] for r in s["cnpg"]} | set(s["own"]))' \
  "A single instance must not get the HA alerts"
check "$work/monitored.json" 'len(s["cnpg"]) == 17' "A single instance gets the 17 other CloudNativePG alerts"
for instances in 2 3; do
  render "$work/instances.yaml" "${monitored[@]}" --set postgres.cluster.instances=$instances
  summary "$work/instances.yaml" > "$work/instances.json"
  check "$work/instances.json" '{"CNPGClusterHACritical", "CNPGClusterHAWarning"} <= set(s["own"])' \
    "$instances instances must get the HA alerts"
  check "$work/instances.json" 'not {"CNPGClusterHACritical", "CNPGClusterHAWarning"} & {r["alert"] for r in s["cnpg"]}' \
    "The copied HA alerts select every cluster of the namespace and must not be rendered"
done
render "$work/excluded.yaml" "${monitored[@]}" --set postgres.cluster.instances=3 \
  --set 'postgres.cluster.monitoring.prometheusRule.excludeRules={CNPGClusterZoneSpreadWarning}'
summary "$work/excluded.yaml" > "$work/excluded.json"
check "$work/excluded.json" '"CNPGClusterZoneSpreadWarning" not in {r["alert"] for r in s["cnpg"]} and len(s["cnpg"]) + len({"CNPGClusterHACritical", "CNPGClusterHAWarning"} & set(s["own"])) == 18' \
  "excludeRules must leave out the named alerts"
render "$work/excluded-ha.yaml" "${monitored[@]}" --set postgres.cluster.instances=3 \
  --set 'postgres.cluster.monitoring.prometheusRule.excludeRules={CNPGClusterHAWarning}'
summary "$work/excluded-ha.yaml" > "$work/excluded-ha.json"
check "$work/excluded-ha.json" '"CNPGClusterHAWarning" not in s["own"] and "CNPGClusterHACritical" in s["own"]' \
  "excludeRules must leave out this chart's HA alerts by name"

# The copied rules equal the rules of the cluster dependency (fails after a dependency upgrade until they are copied).
# The HA alerts of the dependency select only the namespace; this chart's HA alerts equal them with the pod selector
# of the cluster instead.
dependency="$(ls "$chart"/charts/cluster-*.tgz)"
helm template pg-test "$dependency" --namespace torganized-play --set fullnameOverride=pg-test-db \
  --set cluster.instances=3 --set cluster.monitoring.enabled=true --set cluster.monitoring.prometheusRule.enabled=true \
  > "$work/dependency.yaml"
render "$work/parity.yaml" "${monitored[@]}" --set postgres.cluster.instances=3
python3 - "$work/dependency.yaml" "$work/parity.yaml" <<'EOF' || fail "files/cnpg-prometheus-rules differ from the rules of $(basename "$dependency")"
import sys, yaml
def rules(path, name):
    for d in yaml.safe_load_all(open(path)):
        if d and d["kind"] == "PrometheusRule" and d["metadata"]["name"] == name:
            return d["spec"]["groups"][0]["rules"]
    raise SystemExit("missing " + name)
def full(path, name):
    for d in yaml.safe_load_all(open(path)):
        if d and d["kind"] == "PrometheusRule" and d["metadata"]["name"] == name:
            return d["spec"]["groups"]
    raise SystemExit("missing " + name)
ha = {"CNPGClusterHACritical", "CNPGClusterHAWarning"}
upstream = rules(sys.argv[1], "pg-test-db-alert-rules")
assert [r for r in upstream if r["alert"] not in ha] == rules(sys.argv[2], "pg-test-postgres")
own = {r["alert"]: r for r in full(sys.argv[2], "pg-test-postgres")[1]["rules"]}
namespace = 'namespace="torganized-play"'
selector = namespace + ',pod=~"pg-test-db-([1-9][0-9]*)$"'
for r in upstream:
    if r["alert"] in ha:
        mine = own[r["alert"]]
        assert namespace in r["expr"], r["alert"]
        assert " ".join(mine["expr"].split()) == " ".join(r["expr"].replace(namespace, selector).split()), r["alert"]
        assert mine["for"] == r["for"] and mine["labels"] == r["labels"], r["alert"]
EOF

# This chart's alerts. The connections of the application count as 0 without any series.
selector='namespace="torganized-play",pod=~"pg-test-db-([1-9][0-9]*)$"'
connections="(sum by (namespace) (cnpg_backends_total{$selector,datname=\"app\",usename=\"app\"}) or label_replace(vector(0), \"namespace\", \"torganized-play\", \"\", \"\"))"
max_connections="max by (namespace) (cnpg_pg_settings_setting{$selector,name=\"max_connections\"})"
expect() {
  python3 -c '
import json, sys
own = json.load(open(sys.argv[1]))["own"]
alert, severity, duration, expr = sys.argv[2:6]
rule = own.get(alert)
if rule != {"severity": severity, "for": duration, "expr": expr}:
    sys.exit("%s: %s" % (alert, rule))' "$@" || fail "Alert $2 does not match"
}
absent_alert() {
  check "$1" "\"$2\" not in s[\"own\"]" "Alert $2 must not exist here"
}
expect "$work/monitored.json" PostgresConnectionCapacity warning 5m "(0.9 * $max_connections) <= 10"
expect "$work/monitored.json" PostgresLongTransaction warning 5m \
  "max by (namespace) (cnpg_backends_max_tx_duration_seconds{$selector}) > 300"
expect "$work/monitored.json" PostgresDeadlocks warning 5m \
  "sum by (namespace) (increase(cnpg_pg_stat_database_deadlocks{$selector,datname=\"app\"}[15m])) > 0"
expect "$work/monitored.json" PostgresXidAgeHigh warning 5m "max by (namespace) (cnpg_pg_database_xid_age{$selector}) > 1000000000"
expect "$work/monitored.json" PostgresXidWraparound critical 5m "max by (namespace) (cnpg_pg_database_xid_age{$selector}) > 1500000000"
absent_alert "$work/monitored.json" PostgresConnectionsBelowPods
absent_alert "$work/monitored.json" PostgresSingleClientConnection
render "$work/three.yaml" "${monitored[@]}" --set replicaCount=3
summary "$work/three.yaml" > "$work/three.json"
expect "$work/three.json" PostgresConnectionsBelowPods warning 5m "$connections < 3"
absent_alert "$work/three.json" PostgresSingleClientConnection
render "$work/four.yaml" "${monitored[@]}" --set replicaCount=4 --set cnpg.alerts.minConnectionsPerPod=2 \
  --set cnpg.alerts.maxConnectionsPerPod=20
summary "$work/four.yaml" > "$work/four.json"
expect "$work/four.json" PostgresConnectionsBelowPods warning 5m "$connections < 8"
expect "$work/four.json" PostgresSingleClientConnection critical 5m "$connections <= 2"
expect "$work/four.json" PostgresConnectionCapacity warning 5m "(0.9 * $max_connections) <= 80"
render "$work/hpa.yaml" "${monitored[@]}" --set autoscaling.enabled=true
summary "$work/hpa.yaml" > "$work/hpa.json"
pods='max by (namespace) (kube_horizontalpodautoscaler_status_current_replicas{namespace="torganized-play",horizontalpodautoscaler="pg-test"})'
max_pods='max by (namespace) (kube_horizontalpodautoscaler_spec_max_replicas{namespace="torganized-play",horizontalpodautoscaler="pg-test"})'
expect "$work/hpa.json" PostgresConnectionsBelowPods warning 5m "($pods > 2) and on (namespace) ($connections < on (namespace) ($pods * 1))"
expect "$work/hpa.json" PostgresSingleClientConnection critical 5m "($pods > 3) and on (namespace) ($connections <= 1)"
expect "$work/hpa.json" PostgresConnectionCapacity warning 5m "($max_pods * 10) >= on (namespace) (0.9 * $max_connections)"

# Backup alerts only with backups; their metrics follow the backup method.
for alert in PostgresBackupFailed PostgresBackupTooOld PostgresBackupTooOldCritical PostgresNoBackup PostgresWalArchivingFailing; do
  absent_alert "$work/monitored.json" "$alert"
done
backups=(--set postgres.backups.enabled=true --set postgres.backups.endpointURL=https://s3.example
  --set postgres.backups.s3.bucket=b --set postgres.backups.s3.accessKey=a --set postgres.backups.s3.secretKey=s)
for method in barmanObjectStore plugin; do
  render "$work/backup.yaml" "${monitored[@]}" "${backups[@]}" --set postgres.backups.method=$method \
    --set postgres.backups.pluginConfiguration.name=barman-cloud.cloudnative-pg.io
  summary "$work/backup.yaml" > "$work/backup.json"
  prefix="$([ "$method" = plugin ] && echo barman_cloud_cloudnative_pg_io || echo cnpg_collector)"
  available="max by (namespace) (${prefix}_last_available_backup_timestamp{$selector})"
  expect "$work/backup.json" PostgresBackupFailed warning 5m \
    "max by (namespace) (${prefix}_last_failed_backup_timestamp{$selector}) > on (namespace) $available"
  expect "$work/backup.json" PostgresBackupTooOld warning 5m "(time() - $available) > 93600"
  expect "$work/backup.json" PostgresBackupTooOldCritical critical 5m "(time() - $available) > 187200"
  expect "$work/backup.json" PostgresNoBackup warning 26h "absent(${prefix}_last_available_backup_timestamp{$selector})"
  expect "$work/backup.json" PostgresWalArchivingFailing critical 10m \
    "max by (namespace) (cnpg_pg_stat_archiver_last_failed_time{$selector}) > on (namespace) max by (namespace) (cnpg_pg_stat_archiver_last_archived_time{$selector})"
done

# Every alert keeps the namespace label, so Alertmanager routes it to the namespace's receivers.
python3 - "$work/hpa.json" <<'EOF' || fail "Every own alert must aggregate by namespace"
import json, sys
own = json.load(open(sys.argv[1]))["own"]
assert all("by (namespace)" in r["expr"] for r in own.values()), own
EOF

echo "PostgreSQL network access and alerts render successfully"
