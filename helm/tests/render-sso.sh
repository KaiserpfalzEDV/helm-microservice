#!/usr/bin/env bash
# Rendering checks for the optional OpenID Connect configuration (sso.enabled).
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
  helm template sso-test "$chart" --namespace torganized-play \
    --set fullnameOverride=sso-test \
    "$@" > "$out"
}

sso=(
  --set sso.enabled=true
  --set sso.issuerUri=https://sso.example.org/realms/test
  --set sso.clientId=11111111-1111-1111-1111-111111111111
  --set sso.clientSecret=22222222-2222-2222-2222-222222222222
)

# Disabled by default: no Secret, no profile, no SSO_* variables.
render "$work/default.yaml"
for unexpected in 'sso-test-sso' 'SSO_' 'application-sso.yaml'; do
  if grep -q "$unexpected" "$work/default.yaml"; then
    fail "SSO is disabled by default, but the output contains '$unexpected'"
  fi
done

# Checks the rendered output. External Secrets is replaced by values with characters that need escaping. Arguments:
# file, expected profiles, then key=value pairs of expected settings (redirect, roles, groups, resource server).
check() {
  python3 - "$@" <<'PY'
import json, re, sys, yaml
path, expected_profiles, *pairs = sys.argv[1:]
want = dict(p.split("=", 1) for p in pairs)
docs = {(d["kind"], d["metadata"]["name"]): d for d in yaml.safe_load_all(open(path)) if d}

container = docs[("Deployment", "sso-test")]["spec"]["template"]["spec"]["containers"][0]
env = {e["name"]: e.get("value") for e in container["env"]}
assert env["SPRING_PROFILES_INCLUDE"] == expected_profiles, env
assert env["SPRING_CONFIG_ADDITIONAL_LOCATION"] == "file:/etc/spring/", env
assert "envFrom" not in container, "The SSO secret must be mounted, not loaded with envFrom"
assert not any(name.startswith("SSO_") for name in env), env
pod = docs[("Deployment", "sso-test")]["spec"]["template"]["spec"]
sources = next(v for v in pod["volumes"] if v["name"] == "spring-config")["projected"]["sources"]
mounted = {s["secret"]["name"]: s["secret"]["items"][0]["path"] for s in sources if "secret" in s}
assert mounted["sso-test-sso"] == "application-sso.yaml", mounted
assert ("Secret", "sso-test-sso-config") not in docs and ("ExternalSecret", "sso-test-sso-config") not in docs

es = docs[("ExternalSecret", "sso-test-sso")]
assert es["spec"]["secretStoreRef"] == {"kind": "ClusterSecretStore", "name": "bitwarden-secret-store"}, es
assert es["spec"]["refreshInterval"] == want.get("refresh", "30m"), es["spec"]
template = es["spec"]["target"]["template"]
assert template["engineVersion"] == "v2", template
assert template["metadata"]["labels"]["spring.cloud.kubernetes.secret"] == "true", template
assert template["metadata"]["annotations"]["spring.cloud.kubernetes.secret.apps"] == "sso-test", template
keys = {d["secretKey"]: d["remoteRef"]["key"] for d in es["spec"]["data"]}
assert keys == {"clientId": "11111111-1111-1111-1111-111111111111",
                "clientSecret": "22222222-2222-2222-2222-222222222222"}, keys

content = template["data"]["application-sso.yaml"]
content = re.sub(r"\{\{ \.(\w+) \| toJson \}\}", lambda m: json.dumps('v"a: #l\\' + m.group(1)), content)
cfg = yaml.safe_load(content)
oauth2 = cfg["spring"]["security"]["oauth2"]
registration = oauth2["client"]["registration"]["sso"]
expected_registration = {
    "provider": "sso",
    "client-id": 'v"a: #l\\clientId',
    "client-secret": 'v"a: #l\\clientSecret',
    "authorization-grant-type": want.get("grant", "authorization_code"),
    "redirect-uri": want.get("redirect", "{baseUrl}/login/oauth2/code/sso"),
    "scope": want.get("scopes", "openid,profile,email,roles").split(","),
}
if want.get("auth", "client_secret_post"):
    expected_registration["client-authentication-method"] = want.get("auth", "client_secret_post")
assert registration == expected_registration, registration
assert oauth2["client"]["provider"]["sso"] == {"issuer-uri": "https://sso.example.org/realms/test",
                                               "user-name-attribute": "preferred_username"}, oauth2
if want.get("jwt", "yes") == "yes":
    # The audience of the resource server is the client id; there is no separate API audience.
    assert oauth2["resourceserver"] == {"jwt": {"issuer-uri": "https://sso.example.org/realms/test",
                                                "audiences": ['v"a: #l\\clientId']}}, oauth2
else:
    assert "resourceserver" not in oauth2, oauth2
claims = {k: v for k, v in (("roles-claim", want.get("roles", "roles")), ("groups-claim", want.get("groups", "groups")),
                            ("role-group-parent", want.get("parent", ""))) if v}
if claims:
    assert cfg["kp"]["sso"] == claims, cfg
else:
    assert "kp" not in cfg, cfg
assert set(cfg) <= {"spring", "kp"}, cfg
PY
}

render "$work/sso.yaml" "${sso[@]}"
check "$work/sso.yaml" "k8s,sso" || fail "sso renders wrong"

# Custom values: redirect URI (Torg Codex), grant type, scopes, claims, refresh interval.
render "$work/custom.yaml" "${sso[@]}" --set-json 'sso.redirectUri="{baseUrl}/admin/login/oauth2/code/sso"' \
  --set 'sso.scopes={openid}' --set sso.rolesAttribute=resource_access.torg-codex.roles \
  --set sso.groupsAttribute=dcis-groups --set sso.refreshInterval=5m --set sso.roleGroupParent=torg-codex \
  --set sso.clientAuthenticationMethod=client_secret_basic
check "$work/custom.yaml" "k8s,sso" 'redirect={baseUrl}/admin/login/oauth2/code/sso' scopes=openid \
  roles=resource_access.torg-codex.roles groups=dcis-groups refresh=5m parent=torg-codex auth=client_secret_basic \
  || fail "Custom sso values render wrong"

# An empty client authentication method is left out (Spring default).
render "$work/noauth.yaml" "${sso[@]}" --set sso.clientAuthenticationMethod=
check "$work/noauth.yaml" "k8s,sso" auth= || fail "An empty sso.clientAuthenticationMethod must be left out"

# Only the claim properties: kp.sso exists with role-group-parent alone.
render "$work/parent.yaml" "${sso[@]}" --set sso.rolesAttribute= --set sso.groupsAttribute= --set sso.roleGroupParent=dcis
check "$work/parent.yaml" "k8s,sso" roles= groups= parent=dcis || fail "sso.roleGroupParent alone renders wrong"

# Empty claims are left out.
render "$work/noclaims.yaml" "${sso[@]}" --set sso.rolesAttribute= --set sso.groupsAttribute=
check "$work/noclaims.yaml" "k8s,sso" roles= groups= || fail "Empty claims must be left out"

# Order of the profiles together with SMTP and Discord sign-in.
render "$work/all.yaml" "${sso[@]}" --set smtp.enabled=true --set smtp.host=smtp.example.org \
  --set smtp.username=33333333-3333-3333-3333-333333333333 --set smtp.password=44444444-4444-4444-4444-444444444444 \
  --set discord.auth.enabled=true --set discord.auth.clientId=55555555-5555-5555-5555-555555555555 \
  --set discord.auth.clientSecret=66666666-6666-6666-6666-666666666666
check "$work/all.yaml" "k8s,smtp,sso,discord-auth" || fail "Profiles must be k8s,smtp,sso,discord-auth"

# sso.jwtIDP=discord without discord.auth: application-sso.yaml keeps the resource server.
render "$work/discord-off.yaml" "${sso[@]}" --set sso.jwtIDP=discord
check "$work/discord-off.yaml" "k8s,sso" || fail "Without discord.auth the SSO must keep the resource server"

# sso.jwtIDP=discord with discord.auth: application-sso.yaml leaves the resource server out.
render "$work/discord-on.yaml" "${sso[@]}" --set sso.jwtIDP=discord --set discord.auth.enabled=true \
  --set discord.auth.clientId=55555555-5555-5555-5555-555555555555 \
  --set discord.auth.clientSecret=66666666-6666-6666-6666-666666666666
check "$work/discord-on.yaml" "k8s,sso,discord-auth" jwt=no || fail "With sso.jwtIDP=discord the SSO must not write it"

# Invalid and missing values stop the rendering.
if render "$work/invalid.yaml" "${sso[@]}" --set sso.jwtIDP=keycloak 2> /dev/null; then
  fail "Rendering must fail for sso.jwtIDP=keycloak"
fi
if render "$work/invalid.yaml" "${sso[@]}" --set sso.roleGroupParent=/dcis 2> /dev/null; then
  fail "Rendering must fail for a sso.roleGroupParent with slashes"
fi
for missing in sso.issuerUri sso.clientId sso.clientSecret; do
  if render "$work/missing.yaml" "${sso[@]}" --set "$missing=" 2> /dev/null; then
    fail "Rendering must fail without $missing"
  fi
done

echo "render-sso: OK"
