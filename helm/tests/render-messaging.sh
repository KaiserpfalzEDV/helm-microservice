#!/usr/bin/env bash
# Rendering checks for the optional RabbitMQ messaging (messaging.enabled).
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
  helm template msg-test "$chart" --namespace torganized-play \
    --set fullnameOverride=msg-test \
    --set partOf=msg-test-suite \
    --set service.enabled=true \
    "$@" > "$out"
}

messaging=(
  --set messaging.enabled=true
  --set messaging.vhost=torganized-play
  --set messaging.prefix=torg-codex
  --set 'messaging.exchanges[0].name=torg-codex.events'
  --set 'messaging.queues[0].name=torg-codex.cluster-events'
  --set 'messaging.queues[0].type=stream'
  --set 'messaging.queues[0].arguments.x-max-age=10m'
  --set 'messaging.bindings[0].source=torg-codex.events'
  --set 'messaging.bindings[0].destination=torg-codex.cluster-events'
  --set 'messaging.bindings[0].routingKey=torg-codex.cluster.#'
)

# Disabled by default.
helm template msg-test "$chart" --set fullnameOverride=msg-test > "$work/default.yaml"
for unexpected in 'kind: User' 'rabbitmq.com' 'application-messaging' 'checksum/messaging-config' 'messaging-secret'; do
  if grep -q "$unexpected" "$work/default.yaml"; then
    fail "Messaging is disabled by default, but the output contains '$unexpected'"
  fi
done

render "$work/v1.yaml" "${messaging[@]}" --set version=1.0.0
render "$work/v2.yaml" "${messaging[@]}" --set version=2.0.0

# Topology resources.
user="$(doc "$work/v1.yaml" User msg-test)"
grep -qF 'apiVersion: rabbitmq.com/v1beta1' <<< "$user" || fail "Missing User msg-test"
grep -qF 'name: rabbitmq' <<< "$user" || fail "User must reference the cluster"
grep -qF 'namespace: messaging' <<< "$user" || fail "User must reference the cluster namespace"
if grep -q 'importCredentialsSecret' <<< "$user"; then fail "The operator must generate the credentials"; fi

permission="$(doc "$work/v1.yaml" Permission msg-test)"
for expected in 'vhost: "torganized-play"' 'userReference:' 'configure: "^$"' 'write: "^torg-codex\\..*"' \
  'read: "^torg-codex\\..*"' 'namespace: messaging'; do
  grep -qF "$expected" <<< "$permission" || fail "Permission lacks '$expected'"
done

exchange="$(doc "$work/v1.yaml" Exchange msg-test-torg-codex-events)"
for expected in 'name: "torg-codex.events"' 'type: topic' 'durable: true' 'autoDelete: false' 'vhost: "torganized-play"' \
  'namespace: messaging'; do
  grep -qF "$expected" <<< "$exchange" || fail "Exchange lacks '$expected'"
done

queue="$(doc "$work/v1.yaml" Queue msg-test-torg-codex-cluster-events)"
for expected in 'name: "torg-codex.cluster-events"' 'type: stream' 'x-max-age: 10m' 'durable: true' \
  'vhost: "torganized-play"'; do
  grep -qF "$expected" <<< "$queue" || fail "Queue lacks '$expected'"
done

binding="$(doc "$work/v1.yaml" Binding msg-test-torg-codex-events-torg-codex-cluster-events-0)"
for expected in 'source: "torg-codex.events"' 'destination: "torg-codex.cluster-events"' 'destinationType: queue' \
  'routingKey: "torg-codex.cluster.#"' 'vhost: "torganized-play"' 'namespace: messaging'; do
  grep -qF "$expected" <<< "$binding" || fail "Binding lacks '$expected'"
done

# Labels without versions, with the messaging component.
for resource in "$user" "$permission" "$exchange" "$queue" "$binding"; do
  grep -qF 'app.kubernetes.io/component: messaging' <<< "$resource" || fail "Missing messaging component label"
  if grep -qE 'app.kubernetes.io/version|helm.sh/chart' <<< "$resource"; then
    fail "Topology resources must not carry version labels"
  fi
done

# A new application or chart version must not touch the topology resources.
for pair in User:msg-test Permission:msg-test Exchange:msg-test-torg-codex-events \
  Queue:msg-test-torg-codex-cluster-events; do
  diff -q <(doc "$work/v1.yaml" "${pair%%:*}" "${pair#*:}") <(doc "$work/v2.yaml" "${pair%%:*}" "${pair#*:}") > /dev/null \
    || fail "${pair%%:*} changes with the application version"
done

# Read access to the operator's credentials, restricted to its Secret.
role="$(doc "$work/v1.yaml" Role msg-test-secret-reader)"
for expected in '- "msg-test-user-credentials"' 'verbs: ["get"]' 'selfsubjectrulesreviews'; do
  grep -qF -- "$expected" <<< "$role" || fail "Role lacks '$expected'"
done
if grep -qE '"(list|watch)"' <<< "$role"; then fail "Role must not list or watch Secrets"; fi
test -n "$(doc "$work/v1.yaml" ServiceAccount msg-test-secret-reader)" || fail "Missing ServiceAccount msg-test-secret-reader"
rolebinding="$(doc "$work/v1.yaml" RoleBinding msg-test-secret-reader)"
grep -qF 'namespace: torganized-play' <<< "$rolebinding" || fail "RoleBinding must bind the ServiceAccount of the namespace"
store="$(doc "$work/v1.yaml" SecretStore msg-test-secret-reader)"
for expected in 'kubernetes:' 'remoteNamespace: torganized-play' 'name: kube-root-ca.crt' 'name: msg-test-secret-reader'; do
  grep -qF "$expected" <<< "$store" || fail "SecretStore lacks '$expected'"
done

# application-messaging.yaml in the ExternalSecret over the operator's Secret.
secret="$(doc "$work/v1.yaml" ExternalSecret msg-test-messaging)"
for expected in 'kind: SecretStore' 'name: msg-test-secret-reader' 'application-messaging.yaml: |' \
  'host: rabbitmq.messaging.svc' 'port: 5672' 'virtual-host: torganized-play' 'dynamic: false' \
  'username: {{ .username | toJson }}' 'password: {{ .password | toJson }}' 'key: msg-test-user-credentials' \
  'property: username' 'property: password' 'spring.cloud.kubernetes.secret: "true"' \
  'spring.cloud.kubernetes.secret.apps: msg-test'; do
  grep -qF "$expected" <<< "$secret" || fail "ExternalSecret lacks '$expected'"
done
if grep -q 'configtree' <<< "$secret"; then fail "application-messaging.yaml must not import a config tree"; fi
SECRET="$secret" python3 - <<'PY' || fail "application-messaging.yaml is no valid YAML"
import json, os, re, yaml
content = yaml.safe_load(os.environ["SECRET"])["spec"]["target"]["template"]["data"]["application-messaging.yaml"]
content = re.sub(r"\{\{ \.(\w+) \| toJson \}\}", lambda m: json.dumps('p"a: #s\\' + m.group(1)), content)
rabbit = yaml.safe_load(content)["spring"]["rabbitmq"]
assert rabbit["password"] == 'p"a: #s\\password', rabbit
assert rabbit["virtual-host"] == "torganized-play", rabbit
PY

# Wiring into the application.
deployment="$(doc "$work/v1.yaml" Deployment msg-test)"
for expected in 'name: SPRING_PROFILES_INCLUDE' 'value: k8s,messaging' 'name: SPRING_CONFIG_ADDITIONAL_LOCATION' \
  'value: "file:/etc/spring/"' 'mountPath: /etc/spring' 'projected:' 'name: msg-test-messaging' \
  'key: application-messaging.yaml'; do
  grep -qF "$expected" <<< "$deployment" || fail "Deployment lacks '$expected'"
done
if grep -q 'user-credentials' <<< "$deployment"; then fail "The application must not mount the operator's Secret"; fi

# A custom user name selects the credentials secret.
render "$work/user.yaml" "${messaging[@]}" --set messaging.user.name=custom-user
grep -q 'key: custom-user-user-credentials' "$work/user.yaml" || fail "Credentials secret must follow the user name"
test -n "$(doc "$work/user.yaml" User custom-user)" || fail "User must be named custom-user"

# Redis and messaging together: one profile list, one location list.
render "$work/both.yaml" "${messaging[@]}" --set redis.enabled=true
test "$(grep -c 'name: SPRING_PROFILES_INCLUDE' "$work/both.yaml")" -eq 1 || fail "Exactly one SPRING_PROFILES_INCLUDE expected"
test "$(grep -c 'name: SPRING_CONFIG_ADDITIONAL_LOCATION' "$work/both.yaml")" -eq 1 \
  || fail "Exactly one SPRING_CONFIG_ADDITIONAL_LOCATION expected"
both="$(doc "$work/both.yaml" Deployment msg-test)"
grep -qF 'value: k8s,redis,messaging' <<< "$both" || fail "Profiles must be 'k8s,redis,messaging'"
grep -qF 'value: "file:/etc/spring/"' <<< "$both" || fail "One config directory expected"

# JDBC and messaging together: one secret reader with read access to both generated Secrets.
render "$work/jdbc.yaml" "${messaging[@]}" --set postgres.enabled=true --set postgres.fullnameOverride=msg-test-db
test "$(grep -c '^kind: SecretStore' "$work/jdbc.yaml")" -eq 1 || fail "Exactly one SecretStore expected"
role="$(doc "$work/jdbc.yaml" Role msg-test-secret-reader)"
for expected in '- "msg-test-db-app"' '- "msg-test-user-credentials"'; do
  grep -qF -- "$expected" <<< "$role" || fail "Secret reader lacks '$expected'"
done
grep -qF 'value: k8s,jdbc,messaging' <<< "$(doc "$work/jdbc.yaml" Deployment msg-test)" || fail "Profiles must be k8s,jdbc,messaging"
SECRET="$(doc "$work/jdbc.yaml" ExternalSecret msg-test-jdbc)" python3 - <<'PY' || fail "application-jdbc.yaml is no valid YAML"
import json, os, yaml
es = yaml.safe_load(os.environ["SECRET"])
assert es["spec"]["secretStoreRef"]["name"] == "msg-test-secret-reader", es
content = es["spec"]["target"]["template"]["data"]["application-jdbc.yaml"]
content = content.replace('{{ printf "jdbc:postgresql://%s:%s/%s" .host .port .dbname | toJson }}',
                          json.dumps("jdbc:postgresql://msg-test-db-rw:5432/app"))
content = content.replace("{{ .username | toJson }}", json.dumps("app")).replace("{{ .password | toJson }}", json.dumps('p"a: #s\\'))
ds = yaml.safe_load(content)["spring"]["datasource"]
assert ds == {"url": "jdbc:postgresql://msg-test-db-rw:5432/app", "username": "app", "password": 'p"a: #s\\'}, ds
assert [d["remoteRef"]["property"] for d in es["spec"]["data"]] == ["host", "port", "dbname", "username", "password"], es
PY

# The vhost is required.
if render "$work/invalid.yaml" --set messaging.enabled=true 2> /dev/null; then
  fail "An empty messaging.vhost must be rejected"
fi

echo "RabbitMQ messaging renders successfully"
