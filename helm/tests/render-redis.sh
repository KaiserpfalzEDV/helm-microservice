#!/usr/bin/env bash
# Rendering checks for the optional Redis session store (redis.enabled).
set -euo pipefail

chart="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

fail() {
  echo "$1" >&2
  exit 1
}

# Prints the rendered document with the given kind and metadata.name.
doc() {
  awk -v kind="$2" -v name="$3" '
    function flush() { if (k && n) printf "%s", buf; buf = ""; k = 0; n = 0 }
    /^---/ { flush(); next }
    { buf = buf $0 "\n" }
    $0 == "kind: " kind { k = 1 }
    $0 == "  name: " name { n = 1 }
    END { flush() }
  ' "$1"
}

render() {
  local out="$1"
  shift
  helm template redis-test "$chart" --namespace torganized-play \
    --set fullnameOverride=redis-test \
    --set nameOverride=redis-test-app \
    --set component=web \
    --set partOf=redis-test-suite \
    --set serviceAccount.configurationWatcher.enabled=true \
    --set service.enabled=true \
    --set metrics.enabled=true \
    "$@" > "$out"
}

# Disabled by default.
helm template redis-test "$chart" --set fullnameOverride=redis-test > "$work/default.yaml"
for unexpected in 'kind: Redis' 'kind: Password' 'application-redis.yaml' 'checksum/redis-config' 'name: redis-config'; do
  if grep -q "$unexpected" "$work/default.yaml"; then
    fail "Redis is disabled by default, but the output contains '$unexpected'"
  fi
done
test -z "$(doc "$work/default.yaml" NetworkPolicy redis-test-redis)" \
  || fail "Redis is disabled by default, but the output contains its NetworkPolicy"

render "$work/v1.yaml" --set redis.enabled=true --set version=1.0.0
render "$work/v2.yaml" --set redis.enabled=true --set version=2.0.0

# Resources named <fullname>-redis with the session-store component.
for kind in Redis Password ExternalSecret; do
  # grep reads a variable, not a pipe: "grep -q" exits at the first match and a pipe would end with SIGPIPE.
  resource="$(doc "$work/v1.yaml" "$kind" redis-test-redis)"
  grep -q 'app.kubernetes.io/component: session-store' <<< "$resource" \
    || fail "Missing $kind redis-test-redis with app.kubernetes.io/component: session-store"
done

# The operator copies the Redis labels into its pod template and Service selectors, and External Secrets renews the
# password when the labels of the ExternalSecret change: a new application or chart version must not touch them.
for kind in Redis Password ExternalSecret; do
  doc "$work/v1.yaml" "$kind" redis-test-redis > "$work/$kind-v1.yaml"
  doc "$work/v2.yaml" "$kind" redis-test-redis > "$work/$kind-v2.yaml"
  diff -q "$work/$kind-v1.yaml" "$work/$kind-v2.yaml" > /dev/null \
    || fail "$kind redis-test-redis changes with the application version"
  if grep -qE 'app.kubernetes.io/version|helm.sh/chart' "$work/$kind-v1.yaml"; then
    fail "$kind redis-test-redis must not carry version labels"
  fi
done

# Generated password, ACL with the default user disabled, Secret watched by the Configuration Watcher.
externalsecret="$work/ExternalSecret-v1.yaml"
grep -q 'refreshPolicy: OnChange' "$externalsecret" || fail "Password must only be generated on change"
grep -q 'kind: Password' "$externalsecret" || fail "ExternalSecret must use the Password generator"
grep -q 'user default off resetchannels -@all' "$externalsecret" || fail "ACL must disable the default user"
grep -qF 'user redis-test on #{{ .password | sha256sum }} ~spring:session:* resetchannels' "$externalsecret" \
  || fail "ACL must restrict the application user to the session keys with a hashed password"
grep -qF 'password: {{ .password | toJson }}' "$externalsecret" \
  || fail "application-redis.yaml must embed the generated password"
grep -q 'spring.cloud.kubernetes.secret: "true"' "$externalsecret" || fail "Secret must be watched"
grep -q 'spring.cloud.kubernetes.secret.apps: redis-test' "$externalsecret" || fail "Secret must name the application"

redis="$work/Redis-v1.yaml"
grep -q 'secretName: redis-test-redis' "$redis" || fail "Redis must use the generated ACL secret"
grep -q 'key: user.acl' "$redis" || fail "Redis must mount only user.acl"
test "$(grep -c 'tcpSocket:' "$redis")" -eq 2 || fail "Redis needs TCP probes (the default user is disabled)"

# Only the application pods of this release reach Redis, and only on the Redis port; with the exporter (default) the
# monitoring namespace reaches its metrics port 9121, and nothing else.
render "$work/noexporter.yaml" --set redis.enabled=true --set version=1.0.0 --set redis.exporter.enabled=false
policy="$(doc "$work/v1.yaml" NetworkPolicy redis-test-redis)"
plain_policy="$(doc "$work/noexporter.yaml" NetworkPolicy redis-test-redis)"
test -n "$policy" || fail "Missing NetworkPolicy redis-test-redis"
test -n "$plain_policy" || fail "Missing NetworkPolicy redis-test-redis without the exporter"
for p in "$policy" "$plain_policy"; do
  # The policy selects the Redis pod: the operator copies these labels of the Redis resource into the pod template.
  for label in 'app.kubernetes.io/name: redis-test-redis' 'app.kubernetes.io/instance: redis-test'; do
    grep -qxF "      $label" <<< "$p" || fail "NetworkPolicy must select the Redis pod by '$label'"
    grep -qxF "    $label" "$redis" || fail "Redis resource lacks the label '$label' the NetworkPolicy selects"
  done
  grep -qxF '    - Ingress' <<< "$p" || fail "NetworkPolicy must restrict ingress"
  # The Redis pod opens no connections: the exporter reaches Redis on localhost.
  grep -qxF '    - Egress' <<< "$p" || fail "NetworkPolicy must restrict egress"
  grep -qxF '  egress: []' <<< "$p" || fail "NetworkPolicy must deny all egress"
  if grep -q 'ipBlock' <<< "$p"; then
    fail "NetworkPolicy must not admit addresses"
  fi
  # One pod source: the pods of the application Deployment of this release (not the db-update job, not the
  # Configuration Watcher, not another release in the namespace), on TCP 6379 only.
  app_rule="$(awk '/- from:/ { n++ } n == 1' <<< "$p")"
  test "$(grep -c 'podSelector:' <<< "$app_rule")" -eq 1 || fail "The application rule must admit one pod selector"
  if grep -q 'namespaceSelector' <<< "$app_rule"; then
    fail "The application rule must not admit other namespaces"
  fi
  for label in 'app.kubernetes.io/name: redis-test-app' 'app.kubernetes.io/instance: redis-test' \
    'app.kubernetes.io/part-of: redis-test-suite' 'app.kubernetes.io/component: web'; do
    grep -qxF "              $label" <<< "$p" || fail "NetworkPolicy must admit the application pods by '$label'"
    grep -qxF "        $label" <<< "$(doc "$work/v1.yaml" Deployment redis-test)" \
      || fail "Application pods lack the label '$label' the NetworkPolicy admits"
  done
  # The first rule (the application pods) admits the Redis port only.
  first_rule="$(awk '/- from:/ { n++ } n == 1' <<< "$p")"
  grep -qxF '          port: 6379' <<< "$first_rule" \
    || fail "The application rule must admit the Redis port"
  test "$(awk '/- from:/ { n++ } n == 1' <<< "$p" | grep -c 'port:')" -eq 1 \
    || fail "The application rule must admit exactly one port"
done
# Without the exporter: exactly the application rule.
test "$(grep -c -- '- from:' <<< "$plain_policy")" -eq 1 || fail "NetworkPolicy must have one rule without the exporter"
if grep -q 'namespaceSelector' <<< "$plain_policy"; then
  fail "NetworkPolicy must not admit other namespaces without the exporter"
fi
# With the exporter: a second rule for the monitoring namespace, on the exporter port only.
test "$(grep -c -- '- from:' <<< "$policy")" -eq 2 || fail "NetworkPolicy must have two rules with the exporter"
monitoring_rule="$(awk '/- from:/ { n++ } n == 2' <<< "$policy")"
grep -qxF '              kubernetes.io/metadata.name: monitoring' <<< "$monitoring_rule" \
  || fail "The exporter rule must admit the monitoring namespace"
# One peer with both selectors (namespace AND pod), not two peers (namespace OR pod).
test "$(grep -c '^        - [a-zA-Z]*Selector:$' <<< "$monitoring_rule")" -eq 1 \
  || fail "The exporter rule must admit exactly one peer"
grep -qxF '          podSelector:' <<< "$monitoring_rule" \
  || fail "The exporter rule must combine the namespace with a pod selector"
grep -qxF '              app.kubernetes.io/name: prometheus' <<< "$monitoring_rule" \
  || fail "The exporter rule must admit only the Prometheus pods"
if render "$work/anyscraper.yaml" --set redis.enabled=true --set monitor.scraperPodLabels=null 2> /dev/null; then
  fail "Empty monitor.scraperPodLabels must be rejected"
fi
grep -qxF '          port: 9121' <<< "$monitoring_rule" || fail "The exporter rule must admit the exporter port"
test "$(grep -c 'port:' <<< "$monitoring_rule")" -eq 1 || fail "The exporter rule must admit exactly one port"
render "$work/othermonitoring.yaml" --set redis.enabled=true --set monitor.namespace=observability
othermonitoring_policy="$(doc "$work/othermonitoring.yaml" NetworkPolicy redis-test-redis)"
grep -qxF '              kubernetes.io/metadata.name: observability' <<< "$othermonitoring_policy" \
  || fail "The exporter rule must follow monitor.namespace"

# Exporter: own ACL user without keys, own generated password, sidecar reading only that password.
grep -qF 'user redis-test-exporter on #{{ .exporter_password | sha256sum }} resetkeys resetchannels -@all +ping +info ' \
  "$externalsecret" || fail "ACL must define the exporter user without keys and with a hashed password"
grep -qF 'exporter.password: "{{ .exporter_password }}"' "$externalsecret" \
  || fail "Secret must provide exporter.password for the exporter"
grep -qxF '          name: redis-test-redis-exporter' "$externalsecret" \
  || fail "ExternalSecret must use the exporter's Password generator"
grep -qxF '            target: "exporter_password"' "$externalsecret" \
  || fail "ExternalSecret must rename the exporter's generated password"
exporter_password="$(doc "$work/v1.yaml" Password redis-test-redis-exporter)"
grep -q 'app.kubernetes.io/component: session-store' <<< "$exporter_password" \
  || fail "Missing Password redis-test-redis-exporter"
doc "$work/v2.yaml" Password redis-test-redis-exporter > "$work/exporter-v2.yaml"
diff -q <(doc "$work/v1.yaml" Password redis-test-redis-exporter) "$work/exporter-v2.yaml" > /dev/null \
  || fail "Password redis-test-redis-exporter changes with the application version"
for expected in 'redisExporter:' 'image: "quay.io/opstree/redis-exporter:v1.89.0"' 'name: REDIS_USER' \
  'value: "redis-test-exporter"' 'name: REDIS_PASSWORD' 'key: exporter.password' 'readOnlyRootFilesystem: true' \
  'name: REDIS_EXPORTER_DISABLE_SCRAPE_ENDPOINT'; do
  grep -qF "$expected" "$redis" || fail "Redis exporter lacks '$expected'"
done
scrape_disabled="$(grep -A1 'name: REDIS_EXPORTER_DISABLE_SCRAPE_ENDPOINT' "$redis" || true)"
grep -qxF '        value: "true"' <<< "$scrape_disabled" \
  || fail "The exporter's /scrape endpoint must be disabled"
if grep -q 'application-redis.yaml' "$redis"; then
  fail "The Redis pod must not get the application's password"
fi
test -z "$(doc "$work/v1.yaml" PodMonitor redis-test-redis)" || fail "PodMonitor needs monitor.enabled"
render "$work/monitored.yaml" --set redis.enabled=true --set monitor.enabled=true
podmonitor="$(doc "$work/monitored.yaml" PodMonitor redis-test-redis)"
for expected in '      app.kubernetes.io/name: redis-test-redis' '      app.kubernetes.io/instance: redis-test' \
  '    - port: redis-exporter' '      - torganized-play'; do
  grep -qxF "$expected" <<< "$podmonitor" || fail "PodMonitor lacks '$expected'"
done
render "$work/monitored-plain.yaml" --set redis.enabled=true --set monitor.enabled=true --set redis.exporter.enabled=false
test -z "$(doc "$work/monitored-plain.yaml" PodMonitor redis-test-redis)" || fail "PodMonitor needs the exporter"
for unexpected in 'redisExporter:' 'exporter_password' 'redis-test-redis-exporter'; do
  if grep -q "$unexpected" "$work/noexporter.yaml"; then
    fail "Without the exporter, the output must not contain '$unexpected'"
  fi
done

# application-redis.yaml in the ExternalSecret and its wiring into the application.
test -z "$(doc "$work/v1.yaml" ConfigMap redis-test-redis)" || fail "application-redis.yaml must not be a ConfigMap"
for expected in 'application-redis.yaml: |' 'host: redis-test-redis.torganized-play.svc' 'username: redis-test' \
  'namespace: "spring:session"' 'repository-type: default'; do
  grep -qF "$expected" "$externalsecret" || fail "application-redis.yaml lacks '$expected'"
done
if grep -q 'configtree\|spring.data.redis.password:' "$externalsecret"; then
  fail "application-redis.yaml replaces the config tree"
fi
SECRET="$(cat "$externalsecret")" python3 - <<'PY' || fail "application-redis.yaml is no valid YAML"
import json, os, re, yaml
content = yaml.safe_load(os.environ["SECRET"])["spec"]["target"]["template"]["data"]["application-redis.yaml"]
content = re.sub(r"\{\{ \.(\w+) \| toJson \}\}", lambda m: json.dumps('p"a: #s\\' + m.group(1)), content)
spring = yaml.safe_load(content)["spring"]
assert spring["data"]["redis"]["password"] == 'p"a: #s\\password', spring
assert spring["session"]["data"]["redis"]["namespace"] == "spring:session", spring
assert spring["session"]["servlet"]["filter-dispatcher-types"] == "request, error", spring
assert spring["session"]["data"]["redis"]["save-mode"] == "on-set-attribute", spring
assert spring["session"]["data"]["redis"]["flush-mode"] == "on-save", spring
assert spring["session"]["data"]["redis"]["repository-type"] == "default", spring
assert spring["data"]["redis"]["repositories"]["enabled"] is False, spring
assert spring["data"]["redis"]["host"] == "redis-test-redis.torganized-play.svc", spring
assert spring["data"]["redis"]["port"] == 6379, spring
assert spring["data"]["redis"]["username"] == "redis-test", spring
PY

# The Spring Session settings come from redis.session.
render "$work/session.yaml" --set redis.enabled=true --set 'redis.session.filterDispatcherTypes={async,error,request}' \
  --set redis.session.saveMode=always --set redis.session.flushMode=immediate
session_secret="$(doc "$work/session.yaml" ExternalSecret redis-test-redis)"
for expected in 'filter-dispatcher-types: async, error, request' 'save-mode: always' 'flush-mode: immediate'; do
  grep -qF "$expected" <<< "$session_secret" || fail "application-redis.yaml lacks '$expected'"
done

deployment="$(doc "$work/v1.yaml" Deployment redis-test)"
for expected in 'name: SPRING_PROFILES_INCLUDE' 'value: k8s,redis' 'name: SPRING_CONFIG_ADDITIONAL_LOCATION' \
  'value: "file:/etc/spring/"' 'mountPath: /etc/spring' 'projected:' 'name: redis-test-redis' \
  'key: application-redis.yaml'; do
  grep -qF "$expected" <<< "$deployment" || fail "Deployment lacks '$expected'"
done
if grep -q 'checksum/redis-config\|/etc/redis' <<< "$deployment"; then
  fail "The Configuration Watcher restarts the application; no checksum and no old mount paths"
fi

if render "$work/invalid.yaml" --set redis.enabled=true --set redis.sessionNamespace= 2> /dev/null; then
  fail "An empty redis.sessionNamespace must be rejected"
fi

# maxmemory and its policy in the operator's additional Redis configuration.
redis_config="$(doc "$work/v1.yaml" ConfigMap redis-test-redis-config)"
for expected in 'redis-additional.conf: |' '  maxmemory 150mb' '  maxmemory-policy noeviction'; do
  grep -qxF "  $expected" <<< "$redis_config" || fail "redis-additional.conf lacks '$expected'"
done
grep -qxF '    additionalRedisConfig: redis-test-redis-config' "$redis" \
  || fail "Redis must include the additional configuration"
render "$work/nomax.yaml" --set redis.enabled=true --set redis.maxMemory=
nomax_config="$(doc "$work/nomax.yaml" ConfigMap redis-test-redis-config)"
if grep -q 'maxmemory ' <<< "$nomax_config"; then
  fail "An empty redis.maxMemory must not set maxmemory"
fi

# The exporter's ACL user gets neither SLOWLOG GET (command arguments such as session ids) nor CONFIG GET.
for refused in 'config|get' 'slowlog|get'; do
  exporter_acl="$(grep 'user redis-test-exporter ' "$externalsecret" || true)"
  if grep -qF "+$refused" <<< "$exporter_acl"; then
    fail "The exporter's ACL user must not run '$refused'"
  fi
done

# A stable job label for the alerts.
grep -qxF '        - action: replace' <<< "$podmonitor" \
  || fail "PodMonitor relabeling must name the CRD's default action (Argo CD compares list items as a whole)"
grep -qxF '          targetLabel: job' <<< "$podmonitor" || fail "PodMonitor must set the job label"
grep -qxF '          replacement: redis-test-redis' <<< "$podmonitor" || fail "PodMonitor job must be redis-test-redis"

# Alerts: memory always; connections against replicaCount without autoscaling, against the HPA with it.
rule_exprs() {
  doc "$1" PrometheusRule redis-test-redis | python3 -c '
import sys, yaml
for doc in yaml.safe_load_all(sys.stdin):
    for rule in doc["spec"]["groups"][0]["rules"]:
        print(rule["alert"] + "|" + rule["labels"]["severity"] + "|" + rule["for"] + "|" + " ".join(rule["expr"].split()))'
}
expect_rule() {
  grep -qF "$2" <<< "$1" || fail "Missing alert rule '$2'"
}
test -z "$(doc "$work/v1.yaml" PrometheusRule redis-test-redis)" || fail "Redis alerts need monitor.enabled"
test -z "$(doc "$work/monitored-plain.yaml" PrometheusRule redis-test-redis)" || fail "Redis alerts need the exporter"
selector='namespace="torganized-play",job="redis-test-redis"'
connections="(max by (namespace) (redis_connected_clients{$selector}) - 1)"
for replicas in 1 2; do
  render "$work/rules-$replicas.yaml" --set redis.enabled=true --set monitor.enabled=true --set replicaCount=$replicas
  rules="$(rule_exprs "$work/rules-$replicas.yaml")"
  expect_rule "$rules" "RedisMemoryHigh|warning|5m|max by (namespace, job) (redis_memory_used_bytes{$selector}) / max by (namespace, job) (redis_memory_max_bytes{$selector} > 0) > 0.8"
  expect_rule "$rules" "RedisMemoryCritical|critical|5m|max by (namespace, job) (redis_memory_used_bytes{$selector}) / max by (namespace, job) (redis_memory_max_bytes{$selector} > 0) > 0.9"
  if grep -q 'RedisClientConnections\|RedisSingleClientConnection' <<< "$rules"; then
    fail "With replicaCount $replicas there must be no connection alerts"
  fi
done
render "$work/rules-3.yaml" --set redis.enabled=true --set monitor.enabled=true --set replicaCount=3
rules="$(rule_exprs "$work/rules-3.yaml")"
expect_rule "$rules" "RedisClientConnectionsMismatch|warning|5m|$connections != 3"
if grep -q 'RedisSingleClientConnection' <<< "$rules"; then
  fail "With replicaCount 3 there must be no critical connection alert"
fi
render "$work/rules-4.yaml" --set redis.enabled=true --set monitor.enabled=true --set replicaCount=4 \
  --set redis.exporter.alerts.connectionsPerPod=2
rules="$(rule_exprs "$work/rules-4.yaml")"
expect_rule "$rules" "RedisClientConnectionsMismatch|warning|5m|$connections != 8"
expect_rule "$rules" "RedisSingleClientConnection|critical|5m|$connections <= 2"
render "$work/rules-hpa.yaml" --set redis.enabled=true --set monitor.enabled=true --set autoscaling.enabled=true \
  --set replicaCount=1
rules="$(rule_exprs "$work/rules-hpa.yaml")"
pods='max by (namespace) (kube_horizontalpodautoscaler_status_current_replicas{namespace="torganized-play",horizontalpodautoscaler="redis-test"})'
expect_rule "$rules" "RedisClientConnectionsMismatch|warning|5m|($pods > 2) and on (namespace) ($connections != on (namespace) ($pods * 1))"
expect_rule "$rules" "RedisSingleClientConnection|critical|5m|($pods > 3) and on (namespace) ($connections <= 1)"
grep -qxF '  name: redis-test' <<< "$(doc "$work/rules-hpa.yaml" HorizontalPodAutoscaler redis-test)" \
  || fail "The alerts must query the chart's HorizontalPodAutoscaler redis-test"

# Restart and start guard: the checksum of the Secret sources is written into the Secret (config-hash), onto the
# Redis resource (copied into the pod template by the operator), and into the init container that waits for it.
# Prints "<config-hash>|<checksum/redis-secret>|<EXPECTED_CONFIG_HASH>|<checksum/redis-config>|<sync waves>".
hashes() {
  python3 -c '
import sys, yaml
docs = {(d["kind"], d["metadata"]["name"]): d for d in yaml.safe_load_all(open(sys.argv[1])) if d}
es = docs[("ExternalSecret", "redis-test-redis")]
redis = docs[("Redis", "redis-test-redis")]
init = redis["spec"].get("initContainer") or {}
expected = next((e["value"] for e in init.get("env", []) if e["name"] == "EXPECTED_CONFIG_HASH"), "-")
waves = ",".join(sorted("%s/%s=%s" % (k, n, (d["metadata"].get("annotations") or {}).get("argocd.argoproj.io/sync-wave", "0"))
                        for (k, n), d in docs.items() if "redis-test-redis" in n and k != "NetworkPolicy"))
print("|".join([es["spec"]["target"]["template"]["data"]["config-hash"], redis["metadata"]["annotations"]["checksum/redis-secret"],
                expected, redis["metadata"]["annotations"]["checksum/redis-config"], waves]))' "$1"
}
IFS='|' read -r secret_hash annotation_hash expected_hash config_hash waves <<< "$(hashes "$work/v1.yaml")"
[[ "$secret_hash" =~ ^[0-9a-f]{64}$ ]] || fail "config-hash must be a SHA-256 checksum, got '$secret_hash'"
test "$annotation_hash" = "$secret_hash" || fail "checksum/redis-secret must equal the Secret's config-hash"
test "$expected_hash" = "$secret_hash" || fail "The init container must wait for the Secret's config-hash"
[[ "$config_hash" =~ ^[0-9a-f]{64}$ ]] || fail "checksum/redis-config must be a SHA-256 checksum"
for wave in 'ConfigMap/redis-test-redis-config=-1' 'ExternalSecret/redis-test-redis=-1' 'Password/redis-test-redis=-1' \
  'Password/redis-test-redis-exporter=-1' 'Redis/redis-test-redis=0'; do
  grep -qF "$wave" <<< "$waves" || fail "Sync wave '$wave' expected, got '$waves'"
done
test "$(hashes "$work/v2.yaml")" = "$(hashes "$work/v1.yaml")" || fail "The checksums must not depend on the application version"
# Every change of the Secret sources changes config-hash (and with it the passwords and the Redis pod), but not
# checksum/redis-config; a change of redis-additional.conf changes only checksum/redis-config.
for change in 'redis.exporter.commands=-@all +info' 'redis.password.length=40' 'redis.exporter.enabled=false' \
  'redis.sessionNamespace=other:session' 'redis.commands=-@all +@read'; do
  render "$work/changed.yaml" --set redis.enabled=true --set version=1.0.0 --set "$change"
  IFS='|' read -r changed_secret changed_annotation _ changed_config _ <<< "$(hashes "$work/changed.yaml")"
  test "$changed_secret" != "$secret_hash" || fail "config-hash must change with '$change'"
  test "$changed_annotation" = "$changed_secret" || fail "checksum/redis-secret must follow config-hash with '$change'"
  test "$changed_config" = "$config_hash" || fail "checksum/redis-config must not change with '$change'"
done
render "$work/changed.yaml" --set redis.enabled=true --set version=1.0.0 --set redis.maxMemory=100mb
IFS='|' read -r changed_secret _ _ changed_config _ <<< "$(hashes "$work/changed.yaml")"
test "$changed_secret" = "$secret_hash" || fail "A new maxmemory must not renew the passwords"
test "$changed_config" != "$config_hash" || fail "checksum/redis-config must change with maxmemory"
# The init container reads only the config-hash of the Secret, from an optional volume (absent until the key exists).
for expected in 'initContainer:' 'command: ["sh", "-c"]' '/etc/redis-config-hash/config-hash' 'optional: true' \
  'key: config-hash' 'mountPath: /etc/redis-config-hash' 'name: EXPECTED_CONFIG_HASH'; do
  grep -qF "$expected" "$redis" || fail "Redis start guard lacks '$expected'"
done
test "$(grep -c 'key: ' <<< "$(awk '/volumeMount:/,0' "$redis")")" -eq 1 \
  || fail "The start guard volume must mount the config-hash only"
render "$work/nostorage.yaml" --set redis.enabled=true --set redis.storage.enabled=false
nostorage_redis="$(doc "$work/nostorage.yaml" Redis redis-test-redis)"
if grep -qE 'initContainer:|volumeMount:|storage:' <<< "$nostorage_redis"; then
  fail "Without storage the operator cannot mount the start guard volume"
fi
grep -q 'checksum/redis-secret:' <<< "$nostorage_redis" || fail "Without storage Redis must still restart on changes"

# Every container of the Redis pod meets the Pod Security Standard "restricted" (namespaces may enforce it): the Redis
# container (spec.securityContext), the exporter, and the start guard.
python3 - "$redis" <<'EOF' || fail "Every container of the Redis pod must meet the Pod Security Standard restricted"
import sys, yaml
spec = yaml.safe_load(open(sys.argv[1]))["spec"]
contexts = {"redis": spec.get("securityContext"), "exporter": spec["redisExporter"].get("securityContext"),
            "init": spec["initContainer"].get("securityContext")}
for name, context in contexts.items():
    assert context and context.get("allowPrivilegeEscalation") is False, name
    assert context.get("runAsNonRoot") is True or spec["podSecurityContext"].get("runAsNonRoot") is True, name
    assert context.get("capabilities", {}).get("drop") == ["ALL"], name
assert spec["podSecurityContext"]["seccompProfile"]["type"] == "RuntimeDefault"
EOF

echo "Redis session store renders successfully"
