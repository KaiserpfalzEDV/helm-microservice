#!/usr/bin/env bash
# Rendering checks for the optional Spring Boot mail configuration (smtp.enabled).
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
  helm template smtp-test "$chart" --namespace torganized-play \
    --set fullnameOverride=smtp-test \
    "$@" > "$out"
}

smtp=(
  --set smtp.enabled=true
  --set smtp.host=smtp.example.org
  --set smtp.username=11111111-1111-1111-1111-111111111111
  --set smtp.password=22222222-2222-2222-2222-222222222222
  --set 'smtp.fromAddress=Example Sender <sender@example.org>'
)

# Disabled by default.
render "$work/default.yaml"
for unexpected in 'smtp-test-smtp' 'SPRING_MAIL_'; do
  if grep -q "$unexpected" "$work/default.yaml"; then
    fail "SMTP is disabled by default, but the output contains '$unexpected'"
  fi
done

# Port 587: STARTTLS.
render "$work/587.yaml" "${smtp[@]}"
secret="$(doc "$work/587.yaml" ExternalSecret smtp-test-smtp)"
[[ -n "$secret" ]] || fail "Missing ExternalSecret smtp-test-smtp"
for expected in 'name: bitwarden-secret-store' 'kind: ClusterSecretStore' 'engineVersion: v2' 'refreshInterval: "30m"' \
  'spring.cloud.kubernetes.secret: "true"' 'spring.cloud.kubernetes.secret.apps: smtp-test' \
  'application-smtp.yaml: |' 'host: "smtp.example.org"' 'port: 587' 'username: {{ .username | toJson }}' \
  'password: {{ .password | toJson }}' '"[mail.smtp.auth]": true' '"[mail.smtp.starttls.enable]": true' \
  '"[mail.smtp.starttls.required]": true' '"[mail.from]": "Example Sender <sender@example.org>"' \
  'key: 11111111-1111-1111-1111-111111111111' 'key: 22222222-2222-2222-2222-222222222222'; do
  grep -qF "$expected" <<< "$secret" || fail "ExternalSecret lacks '$expected'"
done
if grep -q 'ssl.enable' <<< "$secret"; then fail "Port 587 must not enable implicit TLS"; fi

# The rendered application-smtp.yaml (before External Secrets fills in the credentials) must be valid YAML.
SECRET="$secret" python3 - <<'EOF' || fail "application-smtp.yaml is no valid YAML"
import json, os, re, yaml
content = yaml.safe_load(os.environ["SECRET"])["spec"]["target"]["template"]["data"]["application-smtp.yaml"]
# Stand-in for External Secrets: a password with characters that need escaping.
content = re.sub(r"\{\{ \.(\w+) \| toJson \}\}", lambda m: json.dumps('p"a: #s\\' + m.group(1)), content)
mail = yaml.safe_load(content)["spring"]["mail"]
assert mail["port"] == 587, mail
assert mail["password"] == 'p"a: #s\\password', mail
assert mail["properties"]["[mail.smtp.starttls.required]"] is True, mail
EOF

deployment="$(doc "$work/587.yaml" Deployment smtp-test)"
for expected in 'name: SPRING_PROFILES_INCLUDE' 'value: k8s,smtp' 'value: "file:/etc/spring/"' \
  'mountPath: /etc/spring' 'projected:' 'name: smtp-test-smtp' 'path: application-smtp.yaml'; do
  grep -qF "$expected" <<< "$deployment" || fail "Deployment lacks '$expected'"
done
if grep -q 'envFrom' <<< "$deployment"; then fail "The SMTP secret must be mounted, not loaded with envFrom"; fi

# Together with Redis: both profiles, one location.
render "$work/redis.yaml" "${smtp[@]}" --set redis.enabled=true
deployment="$(doc "$work/redis.yaml" Deployment smtp-test)"
grep -qF 'value: k8s,redis,smtp' <<< "$deployment" || fail "Profiles must be k8s,redis,smtp"
grep -qF 'value: "file:/etc/spring/"' <<< "$deployment" || fail "One location expected"

# All mounted configuration files in /etc/spring: one projected volume, the application configuration first.
render "$work/all.yaml" "${smtp[@]}" --set redis.enabled=true --set messaging.enabled=true \
  --set messaging.vhost=torganized-play --set applicationConfig.enabled=true
deployment="$(doc "$work/all.yaml" Deployment smtp-test)"
grep -qF 'value: k8s,redis,messaging,smtp' <<< "$deployment" || fail "Profiles must be k8s,redis,messaging,smtp"
grep -qF 'value: "file:/etc/spring/"' <<< "$deployment" || fail "One location /etc/spring expected"
test "$(grep -c 'mountPath: /etc/spring' <<< "$deployment")" -eq 1 || fail "Exactly one mount below /etc/spring expected"
SPEC="$deployment" python3 - <<'PY' || fail "The projected volume spring-config must hold all files in this order"
import os, yaml
pod = yaml.safe_load(os.environ["SPEC"])["spec"]["template"]["spec"]
volume = next(v for v in pod["volumes"] if v["name"] == "spring-config")
paths = [i["path"] for s in volume["projected"]["sources"] for i in (s.get("configMap") or s.get("secret"))["items"]]
assert paths == ["application.yaml", "application-k8s.yaml", "application-redis.yaml", "application-messaging.yaml", "application-smtp.yaml"], paths
assert not any("subPath" in m for m in pod["containers"][0]["volumeMounts"] if m["name"] == "spring-config")
PY

# Port 465: implicit TLS.
render "$work/465.yaml" "${smtp[@]}" --set smtp.port=465
secret="$(doc "$work/465.yaml" ExternalSecret smtp-test-smtp)"
grep -qF '"[mail.smtp.ssl.enable]": true' <<< "$secret" || fail "Port 465 must enable implicit TLS"
if grep -q 'starttls' <<< "$secret"; then fail "Port 465 must not use STARTTLS"; fi

# Missing required values fail the rendering.
for missing in smtp.host smtp.username smtp.password; do
  if render "$work/missing.yaml" "${smtp[@]}" --set "$missing=" 2> /dev/null; then
    fail "Rendering must fail without $missing"
  fi
done

echo "render-smtp: OK"
