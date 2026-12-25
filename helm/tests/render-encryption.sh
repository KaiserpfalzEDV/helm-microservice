#!/usr/bin/env bash
# Rendering checks for the optional field encryption (encryption.enabled).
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
  helm template enc-test "$chart" --namespace torganized-play \
    --set fullnameOverride=enc-test \
    "$@" > "$out"
}

# Disabled by default: no Secret, no profile.
render "$work/default.yaml"
for unexpected in 'enc-test-encryption' 'PushSecret' 'application-encryption.yaml'; do
  if grep -q "$unexpected" "$work/default.yaml"; then
    fail "Encryption is disabled by default, but the output contains '$unexpected'"
  fi
done

# Checks the rendered output. Arguments: file, expected profiles, current key, then <id>=<Bitwarden UUID> per key.
check() {
  python3 - "$@" <<'PY'
import base64, re, sys, yaml
path, expected_profiles, current, *specs = sys.argv[1:]
keys = dict(s.split("=", 1) for s in specs)
docs = {(d["kind"], d["metadata"]["name"]): d for d in yaml.safe_load_all(open(path)) if d}

pod = docs[("Deployment", "enc-test")]["spec"]["template"]["spec"]
env = {e["name"]: e.get("value") for e in pod["containers"][0]["env"]}
assert env["SPRING_PROFILES_INCLUDE"] == expected_profiles, env
sources = next(v for v in pod["volumes"] if v["name"] == "spring-config")["projected"]["sources"]
mounted = {s["secret"]["name"]: s["secret"]["items"][0]["path"] for s in sources if "secret" in s}
assert mounted["enc-test-encryption"] == "application-encryption.yaml", mounted

es = docs[("ExternalSecret", "enc-test-encryption")]
assert es["spec"]["secretStoreRef"] == {"kind": "ClusterSecretStore", "name": "bitwarden-secret-store"}, es
template = es["spec"]["target"]["template"]
assert template["engineVersion"] == "v2", template
assert template["metadata"]["labels"]["spring.cloud.kubernetes.secret"] == "true", template
data = {d["secretKey"]: d["remoteRef"]["key"] for d in es["spec"]["data"]}
assert data == {f"key.{k}": v for k, v in keys.items()}, data

# Every template expression resolves to a Base64 of 32 bytes; the result must be valid YAML with the ids as map keys.
values = {k: base64.b64encode(bytes([i]) * 32).decode() for i, k in enumerate(keys)}
content = template["data"]["application-encryption.yaml"]
def resolve(m):
    return '"' + values[m.group(1)[len("key."):]] + '"'
content = re.sub(r'\{\{ index \. "([^"]+)" \| toJson \}\}', resolve, content)
cfg = yaml.safe_load(content)
assert cfg == {"torg": {"encryption": {"current-key": current,
                                      "keys": {f"[{k}]": values[k] for k in keys}}}}, cfg

# The chart never writes Bitwarden secrets.
assert not any(kind in ("PushSecret", "ClusterPushSecret") for kind, _ in docs), list(docs)
PY
}

uuid1=77777777-7777-7777-7777-777777777777

render "$work/vault.yaml" --set encryption.enabled=true --set encryption.currentKey=local \
  --set encryption.keys[0].id=local --set encryption.keys[0].vaultKey=$uuid1
check "$work/vault.yaml" "k8s,encryption" local "local=$uuid1" || fail "Keys from Bitwarden render wrong"

# Rotation: an old and a new key, ids with "_" and "-".
uuid2=88888888-8888-8888-8888-888888888888
uuid3=99999999-9999-9999-9999-999999999999
render "$work/rotation.yaml" --set encryption.enabled=true --set encryption.currentKey=k_2027 \
  --set encryption.keys[0].id=local --set encryption.keys[0].vaultKey=$uuid1 \
  --set encryption.keys[1].id=k_2027 --set encryption.keys[1].vaultKey=$uuid2 \
  --set encryption.keys[2].id=k-2028 --set encryption.keys[2].vaultKey=$uuid3
check "$work/rotation.yaml" "k8s,encryption" k_2027 "local=$uuid1" "k_2027=$uuid2" "k-2028=$uuid3" \
  || fail "Several keys render wrong"

# Order of the profiles together with SSO.
render "$work/all.yaml" --set encryption.enabled=true --set encryption.currentKey=local \
  --set encryption.keys[0].id=local --set encryption.keys[0].vaultKey=$uuid1 \
  --set sso.enabled=true --set sso.issuerUri=https://sso.example.org/realms/test \
  --set sso.clientId=11111111-1111-1111-1111-111111111111 --set sso.clientSecret=22222222-2222-2222-2222-222222222222
check "$work/all.yaml" "k8s,sso,encryption" local "local=$uuid1" || fail "Profiles must be k8s,sso,encryption"

# Invalid values stop the rendering.
expect_failure() {
  local reason="$1"
  shift
  if render "$work/invalid.yaml" --set encryption.enabled=true "$@" 2> /dev/null; then
    fail "Rendering must fail: $reason"
  fi
}
one=(--set encryption.keys[0].id=local --set encryption.keys[0].vaultKey=$uuid1)
expect_failure "no currentKey" "${one[@]}"
expect_failure "unknown currentKey" --set encryption.currentKey=other "${one[@]}"
expect_failure "invalid id" --set encryption.currentKey=a.b --set encryption.keys[0].id=a.b \
  --set encryption.keys[0].vaultKey=$uuid1
expect_failure "id longer than 32" --set encryption.currentKey=abcdefghijklmnopqrstuvwxyz0123456 \
  --set encryption.keys[0].id=abcdefghijklmnopqrstuvwxyz0123456 --set encryption.keys[0].vaultKey=$uuid1
expect_failure "duplicate id" --set encryption.currentKey=local "${one[@]}" \
  --set encryption.keys[1].id=local --set encryption.keys[1].vaultKey=$uuid1
expect_failure "no vaultKey" --set encryption.currentKey=local --set encryption.keys[0].id=local

echo "render-encryption: OK"
