{{/*
Expand the name of the chart.
*/}}
{{- define "microservice.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Create a default fully qualified app name.
We truncate at 63 chars because some Kubernetes name fields are limited to this (by the DNS naming spec).
If release name contains chart name it will be used as a full name.
*/}}
{{- define "microservice.fullname" -}}
{{- if .Values.fullnameOverride }}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- $name := default .Chart.Name .Values.nameOverride }}
{{- if contains $name .Release.Name }}
{{- .Release.Name | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- printf "%s-%s" .Release.Name $name | trunc 63 | trimSuffix "-" }}
{{- end }}
{{- end }}
{{- end }}

{{/*
Create chart name and version as used by the chart label.
*/}}
{{- define "microservice.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Common labels
*/}}
{{- define "microservice.labels" -}}
helm.sh/chart: {{ include "microservice.chart" . }}
{{ include "microservice.selectorLabels" . }}
app.kubernetes.io/version: {{ default .Chart.AppVersion .Values.version | replace "+" "_" | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end }}

{{/*
Selector labels
*/}}
{{- define "microservice.selectorLabels" -}}
app.kubernetes.io/name: {{ include "microservice.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- if .Values.partOf }}
app.kubernetes.io/part-of: {{ .Values.partOf }}
{{- end }}
{{- end }}

{{/*
Name of the service account of the application: serviceAccount.name, by default "<fullname>-app" (at most 63
characters, no trailing dash).
*/}}
{{- define "microservice.serviceAccountName" -}}
{{- if .Values.serviceAccount.create }}
{{- default (printf "%s-app" (include "microservice.fullname" . | trunc 59 | trimSuffix "-")) .Values.serviceAccount.name }}
{{- else }}
{{- default "default" .Values.serviceAccount.name }}
{{- end }}
{{- end }}

{{/*
Spring profiles whose application-<profile>.yaml the chart mounts as file in /etc/spring, in this order, as JSON
list. "k8s" comes first, so that the other profiles override it.
*/}}
{{- define "microservice.springProfiles" -}}
{{- $profiles := list "k8s" }}
{{- if include "microservice.jdbc.enabled" . }}{{ $profiles = append $profiles "jdbc" }}{{ end }}
{{- if .Values.redis.enabled }}{{ $profiles = append $profiles "redis" }}{{ end }}
{{- if .Values.messaging.enabled }}{{ $profiles = append $profiles "messaging" }}{{ end }}
{{- if .Values.smtp.enabled }}{{ $profiles = append $profiles "smtp" }}{{ end }}
{{- if .Values.sso.enabled }}{{ $profiles = append $profiles "sso" }}{{ end }}
{{- if .Values.encryption.enabled }}{{ $profiles = append $profiles "encryption" }}{{ end }}
{{- if .Values.discord.auth.enabled }}{{ $profiles = append $profiles "discord-auth" }}{{ end }}
{{- if .Values.discord.bot.enabled }}{{ $profiles = append $profiles "discord-bot" }}{{ end }}
{{- toJson $profiles }}
{{- end }}

{{/*
Port of the Spring Boot Actuator (management.server.port): metrics.port with metrics.enabled, otherwise 8081. The
Actuator never runs on the application port (ADR-007); the rendering fails if both ports are the same.
*/}}
{{- define "microservice.managementPort" -}}
{{- $port := ternary (.Values.metrics.port | int) 8081 (.Values.metrics.enabled | default false) }}
{{- if eq $port (.Values.service.port | int) }}
{{- fail (printf "The management port %d must differ from service.port: the Actuator never runs on the application port" $port) }}
{{- end }}
{{- $port }}
{{- end }}

{{/*
Secret store of the Bitwarden secrets: secrets.store, or the SecretStore "<fullname>-store" when it is empty.
*/}}
{{- define "microservice.secretStoreRef" -}}
{{- if not .Values.secrets.store }}
kind: SecretStore
name: {{ include "microservice.fullname" . }}-store
{{- else }}
{{- toYaml .Values.secrets.store }}
{{- end }}
{{- end }}

{{/*
ExternalSecret of a Spring profile whose values come from Bitwarden (secrets.store): the frame of "<fullname>-<profile>"
with application-<profile>.yaml. Call with (dict "root" $ "profile" "discord-bot" "config" <application yaml>
"keys" (list (list <secretKey> <Bitwarden UUID> <name of the value>) ...)). Optional "refreshInterval" overrides
secrets.defaultRefreshInterval.
*/}}
{{- define "microservice.bitwardenProfileSecret" -}}
{{- $root := .root }}
{{- $name := include "microservice.springProfile.secretName" (dict "root" $root "profile" .profile) }}
# noinspection KubernetesUnknownResourcesInspection
kind: ExternalSecret
# noinspection KubernetesUnknownResourcesInspection
apiVersion: external-secrets.io/v1
metadata:
  name: {{ $name }}
  labels:
    {{- include "microservice.labels" $root | nindent 4 }}
spec:
  refreshInterval: {{ .refreshInterval | default $root.Values.secrets.defaultRefreshInterval | default "30m" | quote }}
  secretStoreRef:
    {{- include "microservice.secretStoreRef" $root | nindent 4 }}
  target:
    name: {{ $name }}
    creationPolicy: Owner
    deletionPolicy: Retain
    template:
      engineVersion: v2
      mergePolicy: Replace
      metadata:
        labels:
          {{- include "microservice.labels" $root | nindent 10 }}
          # The Configuration Watcher restarts the application when the Secret changes.
          spring.cloud.kubernetes.secret: "true"
        annotations:
          spring.cloud.kubernetes.secret.apps: {{ include "microservice.fullname" $root }}
      data:
        application-{{ .profile }}.yaml: |
          {{- .config | nindent 10 }}
  data:
    {{- range .keys }}
    - secretKey: {{ index . 0 }}
      remoteRef:
        conversionStrategy: Default
        decodingStrategy: None
        metadataPolicy: None
        key: {{ required (printf "%s (Bitwarden UUID) must be set when the profile %s is enabled" (index . 2) $.profile) (index . 1) }}
    {{- end }}
{{- end }}

{{/*
Secret with application-<profile>.yaml of a Spring profile. Call with (dict "root" $ "profile" "redis").
*/}}
{{- define "microservice.springProfile.secretName" -}}
{{- $root := .root }}
{{- if eq .profile "jdbc" }}{{ include "microservice.jdbc.fullname" $root }}
{{- else if eq .profile "redis" }}{{ include "microservice.redis.fullname" $root }}
{{- else if eq .profile "messaging" }}{{ include "microservice.messaging.fullname" $root }}
{{- else }}{{ printf "%s-%s" (include "microservice.fullname" $root) .profile | trunc 63 | trimSuffix "-" }}
{{- end }}
{{- end }}

{{/*
Name of the SecretStore, ServiceAccount, Role, and RoleBinding with which External Secrets reads the Secrets that
operators generate in the namespace of the release (CloudNativePG, RabbitMQ Messaging Topology Operator).
*/}}
{{- define "microservice.secretReader.name" -}}
{{- printf "%s-secret-reader" (include "microservice.fullname" .) | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Secrets the secret reader may get, as JSON list; empty when no option needs it.
*/}}
{{- define "microservice.secretReader.secrets" -}}
{{- $secrets := list }}
{{- if include "microservice.jdbc.enabled" . }}
{{- $secrets = append $secrets (include "microservice.postgres.secretName" .) }}
{{- end }}
{{- if .Values.messaging.enabled }}
{{- $secrets = append $secrets (printf "%s-user-credentials" (include "microservice.messaging.username" .)) }}
{{- end }}
{{- toJson $secrets }}
{{- end }}

{{/*
Image reference of a data image (an entry of .Values.dataImages): <repository>@<digest> or <repository>:<tag>.
*/}}
{{- define "microservice.dataImage.reference" -}}
{{- $repository := required "dataImages[].repository is required" .repository -}}
{{- if .digest -}}
{{- printf "%s@%s" $repository .digest -}}
{{- else -}}
{{- $tag := required (printf "dataImages[%s]: tag or digest is required" .name) .tag -}}
{{- printf "%s:%s" $repository (toString $tag) -}}
{{- end -}}
{{- end }}

{{/*
Whether a data image is mounted into the application pod (deployment, default true).
*/}}
{{- define "microservice.dataImage.inDeployment" -}}
{{- if or (not (hasKey . "deployment")) .deployment }}true{{ end -}}
{{- end }}
