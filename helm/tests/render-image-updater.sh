#!/usr/bin/env bash
# Rendering checks for the Argo CD Image Updater resource (imageUpdater).
set -euo pipefail

chart="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

fail() {
  echo "$1" >&2
  exit 1
}

# Prints the value of a yq expression on the ImageUpdater document of the given file.
iu() {
  yq -r "select(.kind == \"ImageUpdater\") | $2" "$1"
}

expect() {
  local actual
  actual="$(iu "$1" "$2")"
  [ "$actual" = "$3" ] || fail "$2: expected '$3', got '$actual'"
}

cat > "$work/values.yaml" <<'VALUES'
fullnameOverride: iu-test
image:
  repository: quay.io/example/app
  tag: 1.5.0
imageUpdater:
  enabled: true
  writeBack:
    repository: https://github.com/example/gitops.git
    valuesFile: /pandur/example/config/iu-test.image.yml
VALUES

# Disabled by default.
helm template iu-release "$chart" --set fullnameOverride=iu-test > "$work/default.yaml"
if grep -q 'kind: ImageUpdater' "$work/default.yaml"; then
  fail "No ImageUpdater by default"
fi

# Enabled with the required values: defaults for everything else.
helm template iu-release "$chart" -n example -f "$work/values.yaml" > "$work/out.yaml"
test "$(grep -c '^kind: ImageUpdater' "$work/out.yaml")" -eq 1 || fail "Exactly one ImageUpdater expected"
expect "$work/out.yaml" '.apiVersion' 'argocd-image-updater.argoproj.io/v1alpha1'
expect "$work/out.yaml" '.metadata.name' 'iu-test'
expect "$work/out.yaml" '.metadata.namespace' 'argocd'
expect "$work/out.yaml" '.metadata.labels."app.kubernetes.io/instance"' 'iu-release'
expect "$work/out.yaml" '.spec.writeBackConfig.method' 'git:secret:image-updater-git'
expect "$work/out.yaml" '.spec.writeBackConfig.gitConfig.repository' 'https://github.com/example/gitops.git'
expect "$work/out.yaml" '.spec.writeBackConfig.gitConfig.branch' 'main'
expect "$work/out.yaml" '.spec.writeBackConfig.gitConfig.writeBackTarget' \
  'helmvalues:/pandur/example/config/iu-test.image.yml'
expect "$work/out.yaml" '.spec.applicationRefs | length' '1'
expect "$work/out.yaml" '.spec.applicationRefs[0].namePattern' 'iu-release'
expect "$work/out.yaml" '.spec.applicationRefs[0].images | length' '1'
expect "$work/out.yaml" '.spec.applicationRefs[0].images[0].alias' 'app'
expect "$work/out.yaml" '.spec.applicationRefs[0].images[0].imageName' 'quay.io/example/app'
expect "$work/out.yaml" '.spec.applicationRefs[0].images[0].commonUpdateSettings.updateStrategy' 'newest-build'
expect "$work/out.yaml" '.spec.applicationRefs[0].images[0].commonUpdateSettings.allowTags' \
  'regexp:^[0-9]+\.[0-9]+\.[0-9]+(-.+)?-[0-9a-f]{7,40}$'
expect "$work/out.yaml" '.spec.applicationRefs[0].images[0].commonUpdateSettings.ignoreTags' 'null'
expect "$work/out.yaml" '.spec.applicationRefs[0].images[0].commonUpdateSettings.pullSecret' 'null'
expect "$work/out.yaml" '.spec.applicationRefs[0].images[0].manifestTargets.helm.name' 'image.repository'
expect "$work/out.yaml" '.spec.applicationRefs[0].images[0].manifestTargets.helm.tag' 'image.tag'

# Overrides: Application name, image, strategy, tag filters, pull secret, branch, namespace.
# A values file, because --set would take the backslashes of the regular expression as escapes.
cat > "$work/override-values.yaml" <<'VALUES'
imageUpdater:
  namespace: argo
  application: other-app
  alias: web
  imageName: quay.io/example/other
  updateStrategy: semver
  allowTags: 'regexp:^[0-9]+\.[0-9]+\.[0-9]+$'
  ignoreTags:
    - '*-rc*'
  pullSecret: pullsecret:argo/quay-io
  writeBack:
    branch: deploy
VALUES
helm template iu-release "$chart" -f "$work/values.yaml" -f "$work/override-values.yaml" > "$work/override.yaml"
expect "$work/override.yaml" '.metadata.namespace' 'argo'
expect "$work/override.yaml" '.spec.applicationRefs[0].namePattern' 'other-app'
expect "$work/override.yaml" '.spec.applicationRefs[0].images[0].alias' 'web'
expect "$work/override.yaml" '.spec.applicationRefs[0].images[0].imageName' 'quay.io/example/other'
expect "$work/override.yaml" '.spec.applicationRefs[0].images[0].commonUpdateSettings.updateStrategy' 'semver'
expect "$work/override.yaml" '.spec.applicationRefs[0].images[0].commonUpdateSettings.allowTags' \
  'regexp:^[0-9]+\.[0-9]+\.[0-9]+$'
expect "$work/override.yaml" '.spec.applicationRefs[0].images[0].commonUpdateSettings.ignoreTags[0]' '*-rc*'
expect "$work/override.yaml" '.spec.applicationRefs[0].images[0].commonUpdateSettings.pullSecret' \
  'pullsecret:argo/quay-io'
expect "$work/override.yaml" '.spec.writeBackConfig.gitConfig.branch' 'deploy'

# Write-back through Argo CD: no Git settings needed or rendered.
helm template iu-release "$chart" --set fullnameOverride=iu-test --set image.repository=quay.io/example/app \
  --set imageUpdater.enabled=true --set imageUpdater.writeBack.method=argocd > "$work/argocd.yaml"
expect "$work/argocd.yaml" '.spec.writeBackConfig.method' 'argocd'
expect "$work/argocd.yaml" '.spec.writeBackConfig.gitConfig' 'null'

# Git write-back needs the repository and the values file.
if helm template iu-release "$chart" --set fullnameOverride=iu-test --set imageUpdater.enabled=true \
    --set imageUpdater.writeBack.valuesFile=/x.image.yml > "$work/err1.txt" 2>&1; then
  fail "Git write-back without imageUpdater.writeBack.repository must fail"
fi
grep -q 'imageUpdater.writeBack.repository' "$work/err1.txt" || fail "Error message must name the repository value"
if helm template iu-release "$chart" --set fullnameOverride=iu-test --set imageUpdater.enabled=true \
    --set imageUpdater.writeBack.repository=https://github.com/example/gitops.git > "$work/err2.txt" 2>&1; then
  fail "Git write-back without imageUpdater.writeBack.valuesFile must fail"
fi
grep -q 'imageUpdater.writeBack.valuesFile' "$work/err2.txt" || fail "Error message must name the values file value"

# The ImageUpdater must match only the Application of the release: no glob patterns in the Application name.
for pattern in '*' 'torg-*' 'app?' 'app[12]'; do
  if helm template iu-release "$chart" -f "$work/values.yaml" --set "imageUpdater.application=$pattern" \
      > "$work/err3.txt" 2>&1; then
    fail "imageUpdater.application '$pattern' must fail: it could match the Applications of other teams"
  fi
  grep -q 'imageUpdater.application' "$work/err3.txt" || fail "Error message must name imageUpdater.application"
done

echo "image updater: ok"
