{{/*
Name of the Redis session store: the Redis resource and its Service, the generated Secret and the ConfigMap.
*/}}
{{- define "microservice.redis.fullname" -}}
{{- printf "%s-redis" (include "microservice.fullname" .) | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Labels of the Redis session store. They deliberately omit helm.sh/chart and app.kubernetes.io/version:
the redis-operator copies the labels of the Redis resource into its pod template and Service selectors (a changing
label restarts Redis), and External Secrets regenerates the password whenever the labels of an ExternalSecret with
refreshPolicy OnChange change.
*/}}
{{- define "microservice.redis.labels" -}}
app.kubernetes.io/name: {{ include "microservice.redis.fullname" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- if .Values.partOf }}
app.kubernetes.io/part-of: {{ .Values.partOf }}
{{- end }}
app.kubernetes.io/component: session-store
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end }}

{{/*
Redis ACL user of the application.
*/}}
{{- define "microservice.redis.username" -}}
{{- default (include "microservice.fullname" .) .Values.redis.username }}
{{- end }}

{{/*
Redis ACL user of the exporter.
*/}}
{{- define "microservice.redis.exporterUsername" -}}
{{- default (printf "%s-exporter" (include "microservice.redis.username" .)) .Values.redis.exporter.username }}
{{- end }}

{{/*
application-redis.yaml (Spring profile "redis"), a key of the ExternalSecret "<fullname>-redis", mounted at
/etc/spring. The password is an External Secrets template expression, written with toJson: a JSON string is a
valid YAML scalar with every character escaped.
*/}}
{{- define "microservice.redis.applicationConfig" -}}
{{- $session := .Values.redis.session }}
# Profile "redis": HTTP sessions in the Redis "{{ include "microservice.redis.fullname" . }}" (Spring Session),
# written by the microservice Helm chart.
spring:
  session:
    servlet:
      # Dispatcher types of the session filter (redis.session.filterDispatcherTypes). Without ASYNC, an SSE stream
      # that ends after sign-out or expiry does not save the deleted session again ("Session was invalidated").
      filter-dispatcher-types: {{ join ", " $session.filterDispatcherTypes }}
    data:
      redis:
        # Key prefix; the ACL user may only use keys below it.
        namespace: {{ .Values.redis.sessionNamespace | quote }}
        # on-set-attribute: only attributes a request set are written back, so long-running requests never overwrite
        # what another request merged in the meantime.
        save-mode: {{ $session.saveMode }}
        flush-mode: {{ $session.flushMode }}
        # The ACL user has no CONFIG permission, which the "indexed" repository needs for keyspace notifications.
        repository-type: default
  data:
    redis:
      host: {{ include "microservice.redis.fullname" . }}.{{ .Release.Namespace }}.svc
      port: 6379
      username: {{ include "microservice.redis.username" . }}
      password: {{ `{{ .password | toJson }}` }}
      # The ACL user may only use the session keys: Spring Data Redis repositories cannot work.
      repositories:
        enabled: false
{{- end }}

{{/*
Secret sources of the Redis session store: the Password generators and the ExternalSecret "<fullname>-redis".
Parameters: "root" (the chart context) and "hash" (the config-hash written into the Secret; empty to compute it).
*/}}
{{- define "microservice.redis.secretSources" -}}
{{- $root := .root }}
{{- $hash := .hash }}
{{- $name := include "microservice.redis.fullname" $root }}
---
# Password of the application's Redis ACL user, generated in the cluster by External Secrets.
# noinspection KubernetesUnknownResourcesInspection
apiVersion: generators.external-secrets.io/v1alpha1
kind: Password
metadata:
  name: {{ $name }}
  labels:
    {{- include "microservice.redis.labels" $root | nindent 4 }}
  annotations:
    # Argo CD applies the Secret sources before the Redis resource (sync wave 0).
    argocd.argoproj.io/sync-wave: "-1"
spec:
  length: {{ $root.Values.redis.password.length }}
  digits: {{ $root.Values.redis.password.digits }}
  symbols: 0
  noUpper: false
  allowRepeat: true
{{- if $root.Values.redis.exporter.enabled }}
---
# Password of the exporter's Redis ACL user, generated in the cluster by External Secrets.
# noinspection KubernetesUnknownResourcesInspection
apiVersion: generators.external-secrets.io/v1alpha1
kind: Password
metadata:
  name: {{ $name }}-exporter
  labels:
    {{- include "microservice.redis.labels" $root | nindent 4 }}
  annotations:
    # Argo CD applies the Secret sources before the Redis resource (sync wave 0).
    argocd.argoproj.io/sync-wave: "-1"
spec:
  length: {{ $root.Values.redis.password.length }}
  digits: {{ $root.Values.redis.password.digits }}
  symbols: 0
  noUpper: false
  allowRepeat: true
{{- end }}
---
# Secret <fullname>-redis: the Redis ACL file (user.acl, mounted by Redis) and application-redis.yaml (mounted by the
# application in /etc/spring). The password is generated once and only renewed when this ExternalSecret changes,
# which includes every change of application-redis.yaml; the Configuration Watcher then restarts the application,
# Redis needs a pod restart (the operator mounts user.acl with subPath, which never receives updates).
# noinspection KubernetesUnknownResourcesInspection
kind: ExternalSecret
apiVersion: external-secrets.io/v1
metadata:
  name: {{ $name }}
  labels:
    {{- include "microservice.redis.labels" $root | nindent 4 }}
  annotations:
    # Argo CD applies the Secret sources before the Redis resource (sync wave 0).
    argocd.argoproj.io/sync-wave: "-1"
spec:
  refreshPolicy: OnChange
  target:
    name: {{ $name }}
    creationPolicy: Owner
    template:
      engineVersion: v2
      metadata:
        labels:
          {{- include "microservice.redis.labels" $root | nindent 10 }}
          spring.cloud.kubernetes.secret: "true"
        annotations:
          spring.cloud.kubernetes.secret.apps: {{ include "microservice.fullname" $root }}
      data:
        # Redis rejects comment lines in ACL files. The default user must be listed: without it Redis would reset it
        # to "nopass +@all" and ignore requirepass.
        user.acl: |
          user default off resetchannels -@all
          user {{ include "microservice.redis.username" $root }} on #{{`{{ .password | sha256sum }}`}} ~{{ $root.Values.redis.sessionNamespace }}:* resetchannels {{ $root.Values.redis.commands }}
          {{- if $root.Values.redis.exporter.enabled }}
          user {{ include "microservice.redis.exporterUsername" $root }} on #{{`{{ .exporter_password | sha256sum }}`}} resetkeys resetchannels {{ $root.Values.redis.exporter.commands }}
          {{- end }}
        application-redis.yaml: |
          {{- include "microservice.redis.applicationConfig" $root | nindent 10 }}
        {{- if $root.Values.redis.exporter.enabled }}
        # Read by the exporter sidecar only; the Redis pod never gets the application's password.
        exporter.password: {{`"{{ .exporter_password }}"`}}
        {{- end }}
        # Checksum of these Secret sources (rendered with an empty config-hash). The Redis pod waits until its Secret
        # volume carries the checksum it was rendered for, so it never starts with an outdated user.acl.
        config-hash: {{ $hash | quote }}
  dataFrom:
    - sourceRef:
        generatorRef:
          apiVersion: generators.external-secrets.io/v1alpha1
          kind: Password
          name: {{ $name }}
    {{- if $root.Values.redis.exporter.enabled }}
    # Both generators return the key "password"; the exporter's becomes "exporter_password".
    - sourceRef:
        generatorRef:
          apiVersion: generators.external-secrets.io/v1alpha1
          kind: Password
          name: {{ $name }}-exporter
      rewrite:
        - regexp:
            source: "^password$"
            target: "exporter_password"
    {{- end }}
{{- end }}

{{/*
Content of redis-additional.conf, which Redis includes at start.
*/}}
{{- define "microservice.redis.additionalConfig" -}}
{{- if .Values.redis.maxMemory -}}
maxmemory {{ .Values.redis.maxMemory }}
{{ end -}}
maxmemory-policy {{ .Values.redis.maxMemoryPolicy }}
{{- end }}
