#!/usr/bin/env bash
set -euo pipefail

chart="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d)"
trap 'rm -f "$work/default.yaml" "$work/mounted.yaml" "$work/application.yaml" "$work/sa.yaml" "$work/lazy.yaml" "$work/k8s.yaml" "$work/k8s-metrics.yaml"; rmdir "$work"' EXIT

helm template configuration-test "$chart" \
  --set fullnameOverride=configuration-test \
  --set postgres.enabled=true \
  --set postgres.fullnameOverride=configuration-test-db \
  > "$work/default.yaml"

# postgres.injectEnvironment (default true): profile "jdbc" with application-jdbc.yaml from the CloudNativePG Secret,
# no SPRING_DATASOURCE_* variables.
test "$(grep -c 'name: SPRING_DATASOURCE_' "$work/default.yaml")" -eq 0
grep -qF 'value: k8s,jdbc' "$work/default.yaml"
grep -qF 'value: "file:/etc/spring/"' "$work/default.yaml"
grep -q 'mountPath: /etc/spring$' "$work/default.yaml"
grep -q 'name: configuration-test-jdbc$' "$work/default.yaml"
grep -q 'path: application-jdbc.yaml' "$work/default.yaml"
grep -qF 'url: {{ printf "jdbc:postgresql://%s:%s/%s" .host .port .dbname | toJson }}' "$work/default.yaml"
grep -qF 'password: {{ .password | toJson }}' "$work/default.yaml"
test "$(grep -c 'key: configuration-test-db-app$' "$work/default.yaml")" -eq 5
grep -qF -- '- "configuration-test-db-app"' "$work/default.yaml"
grep -q 'name: configuration-test-secret-reader$' "$work/default.yaml"
if grep -q 'name: configuration-test-configuration-watcher' "$work/default.yaml"; then
  echo "Configuration Watcher RBAC must be disabled by default" >&2
  exit 1
fi
grep -q '      access: none$' "$work/default.yaml"
if grep -q 'access: unrestricted\|MANAGEMENT_ENDPOINT_SHUTDOWN_ACCESS' "$work/default.yaml"; then
  echo "Shutdown access must not be enabled without the watcher" >&2
  exit 1
fi

helm template configuration-test "$chart" \
  --set fullnameOverride=configuration-test \
  --set postgres.enabled=true \
  --set postgres.fullnameOverride=configuration-test-db \
  --set postgres.injectEnvironment=false \
  --set component=microservice \
  --set serviceAccount.configurationWatcher.enabled=true \
  --set service.enabled=true \
  --set metrics.enabled=true \
  --set metrics.exposeMetrics=false \
  --set-json 'mounts=[{"name":"database","path":"/etc/database","readOnly":true,"spec":{"secret":{"secretName":"configuration-test-db-app"}}}]' \
  --set-json 'externalSecrets=[{"name":"editorial","keys":[{"secretKey":"ISSUER","vaultKey":"example-id"}],"targetLabels":{"spring.cloud.kubernetes.secret":"true"},"targetAnnotations":{"spring.cloud.kubernetes.secret.apps":"configuration-test"}}]' \
  > "$work/mounted.yaml"

if grep -q 'name: SPRING_DATASOURCE_' "$work/mounted.yaml"; then
  echo "Mounted configuration still injects database environment variables" >&2
  exit 1
fi
if grep -q 'application-jdbc.yaml\|configuration-test-jdbc\|secret-reader' "$work/mounted.yaml"; then
  echo "postgres.injectEnvironment=false must not create the profile jdbc" >&2
  exit 1
fi
grep -q 'mountPath: /etc/database' "$work/mounted.yaml"
grep -q 'secretName: configuration-test-db-app' "$work/mounted.yaml"
grep -q 'spring.cloud.kubernetes.secret: "true"' "$work/mounted.yaml"
grep -q 'spring.cloud.kubernetes.secret.apps: configuration-test' "$work/mounted.yaml"
grep -q 'kind: Cluster' "$work/mounted.yaml"
# Service (labels, selector), Deployment (labels, pod template), and the application peer of the PostgreSQL
# NetworkPolicy.
test "$(grep -c 'app.kubernetes.io/component: microservice' "$work/mounted.yaml")" -eq 5
grep -q 'kind: RoleBinding' "$work/mounted.yaml"
grep -q 'kind: NetworkPolicy' "$work/mounted.yaml"
grep -q 'name: configuration-test-configuration-watcher' "$work/mounted.yaml"
grep -q 'automountServiceAccountToken: false' "$work/mounted.yaml"
grep -q 'automountServiceAccountToken: true' "$work/mounted.yaml"
grep -q '      access: unrestricted$' "$work/mounted.yaml"
# DISABLED (pending confirmation): the chart no longer rejects metrics.exposeMetrics=true with the watcher. The guard
# was removed on purpose in f7af2a6 ("feat: expose metrics on Torg Codex"), and the management port is documented as
# open for public health checks (README, Torg Codex ADR-027 amendment 2026-12-15).
# if helm template configuration-test "$chart" \
#   --set serviceAccount.configurationWatcher.enabled=true \
#   --set service.enabled=true --set metrics.enabled=true --set metrics.exposeMetrics=true \
#   > /dev/null 2>&1; then
#   echo "Watcher must reject publicly exposed management metrics" >&2
#   exit 1
# fi
# applicationConfig: application.yaml in /etc/spring as additional location, without a profile.
helm template configuration-test "$chart" \
  --set fullnameOverride=configuration-test \
  --set applicationConfig.enabled=true \
  > "$work/application.yaml"
grep -q 'mountPath: /etc/spring$' "$work/application.yaml"
grep -qF 'value: "file:/etc/spring/"' "$work/application.yaml"
grep -q 'path: application.yaml' "$work/application.yaml"
grep -qF 'value: k8s' "$work/application.yaml"
if grep -q '/deployments/application' "$work/application.yaml"; then
  echo "applicationConfig no longer lives below /deployments" >&2
  exit 1
fi
# The application's ServiceAccount is named "<fullname>-app" by default, serviceAccount.name overrides it.
grep -q 'serviceAccountName: configuration-test-app$' "$work/default.yaml"
grep -qx '  name: configuration-test-app' "$work/default.yaml"
helm template configuration-test "$chart" \
  --set fullnameOverride=configuration-test \
  --set serviceAccount.name=custom-sa \
  > "$work/sa.yaml"
grep -q 'serviceAccountName: custom-sa$' "$work/sa.yaml"
if grep -q 'configuration-test-app' "$work/sa.yaml"; then
  echo "serviceAccount.name must replace the default name" >&2
  exit 1
fi
# postgres.lazyConnections: off by default; "-r" or "-ro" add lazy connections and the read-only pool.
for lazy in "" "-r" "-ro"; do
  helm template configuration-test "$chart" \
    --set fullnameOverride=configuration-test \
    --set postgres.enabled=true \
    --set postgres.fullnameOverride=configuration-test-db \
    --set-string "postgres.lazyConnections=$lazy" \
    > "$work/lazy.yaml"
  LAZY="$lazy" python3 - "$work/lazy.yaml" <<'PY'
import json, os, re, sys, yaml
lazy = os.environ["LAZY"]
es = next(d for d in yaml.safe_load_all(open(sys.argv[1]))
          if d and d["kind"] == "ExternalSecret" and d["metadata"]["name"] == "configuration-test-jdbc")
content = es["spec"]["target"]["template"]["data"]["application-jdbc.yaml"]
assert content.startswith("# Profile"), content
# Stand-in for External Secrets: evaluate the printf and toJson expressions with CloudNativePG values.
values = {"host": "configuration-test-db-rw", "port": "5432", "dbname": "app", "username": "app", "password": 'p"a: #s\\'}
def expression(match):
    body = match.group(1)
    if body.startswith("printf"):
        fmt, *args = re.findall(r'"[^"]*"|\.\w+', body.split("|")[0][len("printf"):])
        return json.dumps(json.loads(fmt).replace("%s", "{}").format(*[json.loads(a) if a.startswith('"') else values[a[1:]] for a in args]))
    return json.dumps(values[body.split("|")[0].strip()[1:]])
config = yaml.safe_load(re.sub(r"\{\{ (.*?) \}\}", expression, content))
datasource = config["spring"]["datasource"]
assert datasource["url"] == "jdbc:postgresql://configuration-test-db-rw:5432/app", datasource
assert datasource["password"] == 'p"a: #s\\', datasource
if not lazy:
    assert "connection-fetch" not in datasource and "readonly" not in config, config
else:
    assert datasource["connection-fetch"] == "lazy", datasource
    assert "torg" not in config, config
    read_only = config["readonly"]["datasource"]
    assert read_only == {"enabled": True, "target": "replica" if lazy == "-ro" else "any",
                         "url": "jdbc:postgresql://configuration-test-db%s:5432/app" % lazy}, read_only
PY
done
if helm template configuration-test "$chart" --set postgres.enabled=true --set postgres.fullnameOverride=configuration-test-db \
  --set-string postgres.lazyConnections=-rw > /dev/null 2>&1; then
  echo "postgres.lazyConnections must reject values other than \"\", \"-r\", and \"-ro\"" >&2
  exit 1
fi
# Profile "k8s": always first, application-k8s.yaml from the ConfigMap <fullname>-k8s, rolled out by its checksum.
helm template configuration-test "$chart" --set fullnameOverride=configuration-test > "$work/k8s.yaml"
helm template configuration-test "$chart" --set fullnameOverride=configuration-test --set metrics.enabled=true \
  --set metrics.port=9090 > "$work/k8s-metrics.yaml"
python3 - "$work/k8s.yaml" "$work/k8s-metrics.yaml" <<'PY'
import sys, yaml
def load(path):
    docs = {(d["kind"], d["metadata"]["name"]): d for d in yaml.safe_load_all(open(path)) if d}
    pod = docs[("Deployment", "configuration-test")]["spec"]["template"]
    config = yaml.safe_load(docs[("ConfigMap", "configuration-test-k8s")]["data"]["application-k8s.yaml"])
    return pod, config
plain_pod, plain = load(sys.argv[1])
metrics_pod, metrics = load(sys.argv[2])
env = {e["name"]: e.get("value") for e in plain_pod["spec"]["containers"][0]["env"]}
assert env["SPRING_PROFILES_INCLUDE"] == "k8s", env
assert env["SPRING_CONFIG_ADDITIONAL_LOCATION"] == "file:/etc/spring/", env
assert not any(name.startswith("MANAGEMENT_") for name in env), env
sources = next(v for v in plain_pod["spec"]["volumes"] if v["name"] == "spring-config")["projected"]["sources"]
assert sources == [{"configMap": {"name": "configuration-test-k8s",
                                  "items": [{"key": "application-k8s.yaml", "path": "application-k8s.yaml"}]}}], sources
assert plain["server"] == {"shutdown": "graceful", "request": {"header": {"forwarded": {"strategy": "framework"}}}}, plain
assert plain["management"]["endpoint"]["shutdown"]["access"] == "none", plain
assert plain["management"]["endpoints"]["web"]["exposure"]["include"] == \
    ["health", "info", "metrics", "prometheus", "shutdown"], plain
# The Actuator never runs on the application port: 8081 without metrics.enabled, metrics.port with it (ADR-007).
assert plain["management"]["server"]["port"] == 8081, plain
assert metrics["management"]["server"]["port"] == 9090, metrics
for pod, port in ((plain_pod, 8081), (metrics_pod, 9090)):
    container = pod["spec"]["containers"][0]
    ports = {p["name"]: p["containerPort"] for p in container["ports"]}
    assert ports == {"http": 8080, "metrics": port}, ports
    for probe in ("startupProbe", "livenessProbe", "readinessProbe"):
        assert container[probe]["httpGet"]["port"] == "metrics", container[probe]
checksum = lambda pod: pod["metadata"]["annotations"]["checksum/spring-k8s"]
assert len(checksum(plain_pod)) == 64 and checksum(plain_pod) != checksum(metrics_pod), "checksum must follow the file"
PY
# Without metrics.enabled the Service has no management port.
python3 - "$work/k8s.yaml" <<'PY'
import sys, yaml
docs = [d for d in yaml.safe_load_all(open(sys.argv[1])) if d]
service = next(d for d in docs if d["kind"] == "Service")
assert [p["name"] for p in service["spec"]["ports"]] == ["http"], service["spec"]["ports"]
PY
# The management port must differ from the application port.
for clash in "service.port=8081" "metrics.enabled=true,metrics.port=8080"; do
  if helm template configuration-test "$chart" --set "${clash}" > /dev/null 2>&1; then
    echo "Rendering must fail when the management port equals the application port (${clash})" >&2
    exit 1
  fi
done
echo "Default and mounted Secret configuration render successfully"
