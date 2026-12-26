#!/usr/bin/env bash
# Rendering checks for the defaults of External Secrets in every ExternalSecret of the chart. The API server adds the
# defaults of the CRD to the live objects. Argo CD compares the lists spec.data and spec.dataFrom as a whole, so a
# missing default inside them shows the ExternalSecret as OutOfSync. The chart therefore renders all defaults.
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
  helm template es-test "$chart" --namespace torganized-play \
    --set fullnameOverride=es-test \
    "$@" > "$out"
}

all=(
  --set postgres.enabled=true
  --set postgres.fullnameOverride=es-test-db
  --set messaging.enabled=true
  --set messaging.vhost=torganized-play
  --set sso.enabled=true
  --set sso.issuerUri=https://sso.example.org/realms/test
  --set sso.clientId=11111111-1111-1111-1111-111111111111
  --set sso.clientSecret=22222222-2222-2222-2222-222222222222
  --set encryption.enabled=true
  --set encryption.currentKey=local
  --set 'encryption.keys[0].id=local'
  --set 'encryption.keys[0].vaultKey=33333333-3333-3333-3333-333333333333'
  --set smtp.enabled=true
  --set smtp.host=smtp.example.org
  --set smtp.username=44444444-4444-4444-4444-444444444444
  --set smtp.password=55555555-5555-5555-5555-555555555555
  --set discord.auth.enabled=true
  --set discord.auth.clientId=66666666-6666-6666-6666-666666666666
  --set discord.auth.clientSecret=77777777-7777-7777-7777-777777777777
  --set discord.bot.enabled=true
  --set discord.bot.applicationId=88888888-8888-8888-8888-888888888888
  --set discord.bot.publicKey=99999999-9999-9999-9999-999999999999
  --set discord.bot.token=aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa
  --set redis.enabled=true
  --set 'externalSecrets[0].name=plain'
  --set 'externalSecrets[0].vaultKey=bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb'
  --set 'externalSecrets[0].keys[0].secretKey=token'
  --set 'externalSecrets[1].name=labelled'
  --set 'externalSecrets[1].targetLabels.example\.org/team=games'
  --set 'externalSecrets[1].keys[0].secretKey=token'
  --set 'externalSecrets[1].keys[0].vaultKey=cccccccc-cccc-cccc-cccc-cccccccccccc'
  --set 'externalSecrets[1].keys[0].vaultProperty=value'
  --set 'externalSecrets[1].keys[0].decodingStrategy=Base64'
)

render "$work/all.yaml" "${all[@]}"

python3 - "$work/all.yaml" <<'PY' || fail "An ExternalSecret lacks a default of External Secrets"
import sys, yaml

expected = {
    "es-test-jdbc", "es-test-messaging", "es-test-sso", "es-test-encryption", "es-test-smtp",
    "es-test-discord-auth", "es-test-discord-bot", "es-test-plain", "es-test-labelled",
}
seen = set()
for doc in yaml.safe_load_all(open(sys.argv[1])):
    if not doc or doc.get("kind") != "ExternalSecret":
        continue
    name = doc["metadata"]["name"]
    # The text of the Redis ExternalSecret feeds its own config-hash: any change renews the Redis passwords. It has no
    # list entry with a default, so Argo CD reports it as synced without the defaults.
    if name == "es-test-redis":
        continue
    seen.add(name)
    spec = doc["spec"]
    assert spec["refreshInterval"], name
    assert spec["secretStoreRef"]["kind"] in ("SecretStore", "ClusterSecretStore"), name
    target = spec["target"]
    assert target["creationPolicy"] == "Owner", (name, target)
    assert target["deletionPolicy"] == "Retain", (name, target)
    if "template" in target:
        assert target["template"]["engineVersion"] == "v2", (name, target["template"])
        assert target["template"]["mergePolicy"] == "Replace", (name, target["template"])
    assert spec["data"], name
    for entry in spec["data"]:
        ref = entry["remoteRef"]
        assert ref["key"], (name, entry)
        assert ref["conversionStrategy"] == "Default", (name, entry)
        assert ref["metadataPolicy"] == "None", (name, entry)
        want = "Base64" if name == "es-test-labelled" else "None"
        assert ref["decodingStrategy"] == want, (name, entry)
assert seen == expected, sorted(expected ^ seen)
PY

# The user-defined ExternalSecret without target labels or annotations renders no template.
python3 - "$work/all.yaml" <<'PY' || fail "es-test-plain must not render a target template"
import sys, yaml
docs = [d for d in yaml.safe_load_all(open(sys.argv[1])) if d and d.get("metadata", {}).get("name") == "es-test-plain"]
assert len(docs) == 1 and "template" not in docs[0]["spec"]["target"], docs
PY

echo "render-external-secrets: OK"
