#!/usr/bin/env bash
# Rendering checks for the optional Discord profiles (discord.auth.enabled, discord.bot.enabled).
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
  helm template discord-test "$chart" --namespace torganized-play \
    --set fullnameOverride=discord-test \
    "$@" > "$out"
}

auth=(
  --set discord.auth.enabled=true
  --set discord.auth.clientId=11111111-1111-1111-1111-111111111111
  --set discord.auth.clientSecret=22222222-2222-2222-2222-222222222222
)
bot=(
  --set discord.bot.enabled=true
  --set discord.bot.applicationId=33333333-3333-3333-3333-333333333333
  --set discord.bot.publicKey=44444444-4444-4444-4444-444444444444
  --set discord.bot.token=55555555-5555-5555-5555-555555555555
)

# Disabled by default.
render "$work/default.yaml"
for unexpected in 'discord-auth' 'discord-bot' 'DISCORD_'; do
  if grep -q "$unexpected" "$work/default.yaml"; then
    fail "Discord is disabled by default, but the output contains '$unexpected'"
  fi
done

# Checks the rendered output; External Secrets is replaced by values with characters that need escaping.
check() {
  python3 - "$@" <<'PY'
import json, re, sys, yaml
path, expected_profiles, *parts = sys.argv[1:]
docs = {(d["kind"], d["metadata"]["name"]): d for d in yaml.safe_load_all(open(path)) if d}
pod = docs[("Deployment", "discord-test")]["spec"]["template"]["spec"]
env = {e["name"]: e.get("value") for e in pod["containers"][0]["env"]}
assert env["SPRING_PROFILES_INCLUDE"] == expected_profiles, env
sources = next(v for v in pod["volumes"] if v["name"] == "spring-config")["projected"]["sources"]
mounted = {s["secret"]["name"]: s["secret"]["items"][0]["path"] for s in sources if "secret" in s}

def config(name, key):
    es = docs[("ExternalSecret", name)]
    assert es["spec"]["secretStoreRef"] == {"kind": "ClusterSecretStore", "name": "bitwarden-secret-store"}, es
    labels = es["spec"]["target"]["template"]["metadata"]["labels"]
    assert labels["spring.cloud.kubernetes.secret"] == "true", labels
    assert mounted[name] == key, mounted
    content = es["spec"]["target"]["template"]["data"][key]
    content = re.sub(r"\{\{ \.(\w+) \| toJson \}\}", lambda m: json.dumps('v"a: #l\\' + m.group(1)), content)
    return yaml.safe_load(content), {d["secretKey"]: d["remoteRef"]["key"] for d in es["spec"]["data"]}

if "auth" in parts:
    cfg, keys = config("discord-test-discord-auth", "application-discord-auth.yaml")
    assert keys == {"clientId": "11111111-1111-1111-1111-111111111111",
                    "clientSecret": "22222222-2222-2222-2222-222222222222"}, keys
    client = cfg["spring"]["security"]["oauth2"]["client"]
    registration = client["registration"]["discord"]
    assert registration["provider"] == "discord", registration
    assert registration["client-id"] == 'v"a: #l\\clientId', registration
    assert registration["client-secret"] == 'v"a: #l\\clientSecret', registration
    assert registration["authorization-grant-type"] == "authorization_code", registration
    assert registration["scope"] == ["identify", "email", "connections"], registration
    assert registration["redirect-uri"] == "{baseUrl}/login/oauth2/code/discord", registration
    assert registration["client-authentication-method"] == "client_secret_post", registration
    assert client["provider"]["discord"] == {
        "authorization-uri": "https://discord.com/oauth2/authorize",
        "token-uri": "https://discord.com/api/oauth2/token",
        "user-info-uri": "https://discord.com/api/users/@me",
        "user-name-attribute": "username"}, client
else:
    assert ("ExternalSecret", "discord-test-discord-auth") not in docs

if "bot" in parts:
    cfg, keys = config("discord-test-discord-bot", "application-discord-bot.yaml")
    assert keys == {"applicationId": "33333333-3333-3333-3333-333333333333",
                    "publicKey": "44444444-4444-4444-4444-444444444444",
                    "token": "55555555-5555-5555-5555-555555555555"}, keys
    assert cfg["discord"]["bot"] == {"enabled": True, "application-id": 'v"a: #l\\applicationId',
                                     "public-key": 'v"a: #l\\publicKey', "bot-token": 'v"a: #l\\token'}, cfg
    assert set(cfg) == {"discord"}, "application-discord-bot.yaml holds discord.bot only, no DISCORD_* aliases"
else:
    assert ("ExternalSecret", "discord-test-discord-bot") not in docs
PY
}

render "$work/auth.yaml" "${auth[@]}"
check "$work/auth.yaml" "k8s,discord-auth" auth || fail "discord.auth renders wrong"

render "$work/bot.yaml" "${bot[@]}"
check "$work/bot.yaml" "k8s,discord-bot" bot || fail "discord.bot renders wrong"

render "$work/both.yaml" "${auth[@]}" "${bot[@]}" --set smtp.enabled=true --set smtp.host=smtp.example.org \
  --set smtp.username=66666666-6666-6666-6666-666666666666 --set smtp.password=77777777-7777-7777-7777-777777777777
check "$work/both.yaml" "k8s,smtp,discord-auth,discord-bot" auth bot || fail "Both Discord profiles render wrong"

# The JWT resource server comes from the SSO (sso.enabled), never from Discord's own tokens. sso.jwtIDP decides which
# file writes it; issuer and audience are always those of the SSO.
if grep -q 'resourceserver' "$work/auth.yaml"; then fail "Without sso.enabled there is no resource server"; fi
sso=(
  --set sso.enabled=true
  --set sso.issuerUri=https://sso.example.org/realms/test
  --set sso.clientId=88888888-8888-8888-8888-888888888888
  --set sso.clientSecret=99999999-9999-9999-9999-999999999999
)
jwt() {
  SECRET="$(cat "$1")" python3 - "$2" <<'PY'
import os, re, sys, yaml
idp = sys.argv[1]
docs = {(d["kind"], d["metadata"]["name"]): d for d in yaml.safe_load_all(os.environ["SECRET"]) if d}
def load(name, key):
    es = docs[("ExternalSecret", name)]
    content = es["spec"]["target"]["template"]["data"][key]
    content = re.sub(r"\{\{ \.(\w+) \| toJson \}\}", lambda m: '"' + m.group(1) + '"', content)
    return yaml.safe_load(content)["spring"]["security"]["oauth2"], {d["secretKey"]: d["remoteRef"]["key"] for d in es["spec"]["data"]}
discord, discord_keys = load("discord-test-discord-auth", "application-discord-auth.yaml")
sso, _ = load("discord-test-sso", "application-sso.yaml")
expected = {"jwt": {"issuer-uri": "https://sso.example.org/realms/test", "audiences": []}}
if idp == "sso":
    expected["jwt"]["audiences"] = ["clientId"]
    assert sso["resourceserver"] == expected, sso
    assert "resourceserver" not in discord, discord
    assert "ssoClientId" not in discord_keys, discord_keys
else:
    expected["jwt"]["audiences"] = ["ssoClientId"]
    assert discord["resourceserver"] == expected, discord
    assert "resourceserver" not in sso, sso
    assert discord_keys["ssoClientId"] == "88888888-8888-8888-8888-888888888888", discord_keys
container = docs[("Deployment", "discord-test")]["spec"]["template"]["spec"]["containers"][0]
assert "envFrom" not in container, container
assert not any(e["name"].startswith("SSO_") for e in container["env"]), container["env"]
PY
}
render "$work/sso.yaml" "${auth[@]}" "${sso[@]}"
jwt "$work/sso.yaml" sso || fail "sso.jwtIDP=sso: only application-sso.yaml may hold the JWT resource server"
render "$work/sso-discord.yaml" "${auth[@]}" "${sso[@]}" --set sso.jwtIDP=discord
jwt "$work/sso-discord.yaml" discord || fail "sso.jwtIDP=discord: only application-discord-auth.yaml may hold it"
check "$work/sso.yaml" "k8s,sso,discord-auth" auth || fail "Profiles with SSO must be k8s,sso,discord-auth"

# A custom redirect URI and scopes.
render "$work/custom.yaml" "${auth[@]}" --set 'discord.auth.redirectUri=https://example.org/login/discord' \
  --set 'discord.auth.scopes={identify}'
grep -qF 'redirect-uri: "https://example.org/login/discord"' "$work/custom.yaml" || fail "discord.auth.redirectUri unused"
if grep -q '"email"' "$work/custom.yaml"; then fail "discord.auth.scopes must replace the default scopes"; fi

# Missing Bitwarden UUIDs stop the rendering.
for missing in discord.auth.clientId discord.auth.clientSecret; do
  if render "$work/missing.yaml" "${auth[@]}" --set "$missing=" 2> /dev/null; then fail "Rendering must fail without $missing"; fi
done
for missing in discord.bot.applicationId discord.bot.publicKey discord.bot.token; do
  if render "$work/missing.yaml" "${bot[@]}" --set "$missing=" 2> /dev/null; then fail "Rendering must fail without $missing"; fi
done

echo "render-discord: OK"
