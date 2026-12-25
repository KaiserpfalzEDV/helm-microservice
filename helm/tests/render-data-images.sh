#!/usr/bin/env bash
# Rendering checks for init containers (initContainers) and data images (dataImages, Kubernetes image volumes).
set -euo pipefail

chart="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

fail() {
  echo "$1" >&2
  exit 1
}

# Prints the rendered document with the given kind.
doc() {
  awk -v kind="$2" '
    function flush() { if (k) printf "%s", buf; buf = ""; k = 0 }
    /^---/ { flush(); next }
    { buf = buf $0 "\n" }
    $0 == "kind: " kind { k = 1 }
    END { flush() }
  ' "$1"
}

cat > "$work/values.yaml" <<'VALUES'
fullnameOverride: data-test
image:
  repository: quay.io/example/app
  tag: 1.5.0
dbUpdate:
  enabled: true
  image:
    repository: quay.io/example/db-updater
    tag: latest
  command: [java, "-Dloader.path=/schema,/data", -cp, /app.jar, org.springframework.boot.loader.launch.PropertiesLauncher]
  args: [--update-database]
initContainers:
  - name: show-data
    image: "quay.io/example/tools:{{ .Values.image.tag }}"
    command: ["ls", "/data"]
    volumeMounts:
      - name: data
        mountPath: /data
        readOnly: true
dataImages:
  - name: schema
    repository: quay.io/example/schema
    tag: 1.5.0
    mountPath: /schema
    deployment: false
    dbUpdate: true
  - name: data
    repository: quay.io/example/data-open
    digest: sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef
    tag: ignored
    pullPolicy: Always
    mountPath: /data
    dbUpdate: true
  - name: gated
    repository: quay.io/example/data-closed
    tag: 1.5.0
    mountPath: /data/gated
    subPath: gated
VALUES

# Disabled by default.
helm template data-test "$chart" --set fullnameOverride=data-test > "$work/default.yaml"
for unexpected in 'initContainers:' 'image:\n *reference' 'reference:'; do
  if grep -qP "$unexpected" "$work/default.yaml"; then
    fail "No init containers and data images by default, but the output contains '$unexpected'"
  fi
done

helm template data-test "$chart" -f "$work/values.yaml" > "$work/out.yaml"
doc "$work/out.yaml" Deployment > "$work/deployment.yaml"
doc "$work/out.yaml" Job > "$work/job.yaml"

# Init containers are rendered as template and copied in order.
grep -q '      initContainers:' "$work/deployment.yaml" || fail "Deployment without initContainers"
grep -q 'image: quay.io/example/tools:1.5.0' "$work/deployment.yaml" \
  || fail "Init container image not rendered from the template"

# Deployment: data and gated (default deployment: true), not schema (deployment: false).
grep -q 'reference: quay.io/example/data-open@sha256:0123456789abcdef' "$work/deployment.yaml" \
  || fail "Deployment: the digest must take precedence over the tag"
grep -q 'pullPolicy: Always' "$work/deployment.yaml" || fail "Deployment: pullPolicy of the data image missing"
grep -q 'reference: quay.io/example/data-closed:1.5.0' "$work/deployment.yaml" \
  || fail "Deployment: gated data image missing"
grep -q 'subPath: gated' "$work/deployment.yaml" || fail "Deployment: subPath of the gated data image missing"
if grep -q 'quay.io/example/schema' "$work/deployment.yaml"; then
  fail "Deployment must not mount the schema image (deployment: false)"
fi
test "$(grep -c 'readOnly: true' "$work/deployment.yaml")" -ge 3 || fail "Deployment: data images must be read-only"

# Job: schema and data (dbUpdate: true), not gated.
grep -q 'reference: quay.io/example/schema:1.5.0' "$work/job.yaml" || fail "Job: schema image missing"
grep -q 'mountPath: /schema' "$work/job.yaml" || fail "Job: /schema mount missing"
grep -q 'reference: quay.io/example/data-open@sha256' "$work/job.yaml" || fail "Job: data image missing"
grep -q 'mountPath: /data$' "$work/job.yaml" || fail "Job: /data mount missing"
if grep -q 'data-closed' "$work/job.yaml"; then
  fail "Job must not mount the gated data image (dbUpdate not set)"
fi

# The job replaces the entrypoint of the image when dbUpdate.command is set.
grep -q -- '- -Dloader.path=/schema,/data' "$work/job.yaml" || fail "Job: command missing"
grep -q -- '- --update-database' "$work/job.yaml" || fail "Job: args missing"
if grep -q -- 'command:' "$work/default.yaml"; then
  fail "Without dbUpdate.command the job keeps the entrypoint of the image"
fi

# A data image needs a tag or a digest.
if helm template data-test "$chart" --set fullnameOverride=data-test \
    --set 'dataImages[0].name=data' --set 'dataImages[0].repository=quay.io/example/data' \
    --set 'dataImages[0].mountPath=/data' > /dev/null 2>&1; then
  fail "A data image without tag and digest must fail"
fi

echo "data images: ok"
