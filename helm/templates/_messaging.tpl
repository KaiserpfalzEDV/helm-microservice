{{/*
Name of the ExternalSecret and Secret with application-messaging.yaml.
*/}}
{{- define "microservice.messaging.fullname" -}}
{{- printf "%s-messaging" (include "microservice.fullname" .) | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Labels of the RabbitMQ topology resources. They deliberately omit helm.sh/chart and app.kubernetes.io/version:
a label change on a custom resource only causes needless churn.
*/}}
{{- define "microservice.messaging.labels" -}}
app.kubernetes.io/name: {{ include "microservice.fullname" . }}-messaging
app.kubernetes.io/instance: {{ .Release.Name }}
{{- if .Values.partOf }}
app.kubernetes.io/part-of: {{ .Values.partOf }}
{{- end }}
app.kubernetes.io/component: messaging
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end }}

{{/*
Kubernetes name of a topology resource: <fullname>-<name with dots replaced by dashes>, lowercase, at most 63
characters, no trailing dash. Call with (dict "root" $ "name" "torg-codex.events").
*/}}
{{- define "microservice.messaging.resourceName" -}}
{{- $name := printf "%s-%s" (include "microservice.fullname" .root) (.name | replace "." "-") | lower | trunc 63 }}
{{- regexReplaceAll "-+$" $name "" }}
{{- end }}

{{/*
Kubernetes name of a binding: <fullname>-<source>-<destination>-<index>. The index stays intact when the name is
truncated. Call with (dict "root" $ "binding" . "index" 0).
*/}}
{{- define "microservice.messaging.bindingName" -}}
{{- $suffix := printf "-%d" .index -}}
{{- $base := printf "%s-%s-%s" (include "microservice.fullname" .root) (.binding.source | replace "." "-") (.binding.destination | replace "." "-") | lower | trunc (int (sub 63 (len $suffix))) -}}
{{- printf "%s%s" (regexReplaceAll "-+$" $base "") $suffix }}
{{- end }}

{{/*
RabbitMQ user of the application (the operator stores the credentials in the Secret <name>-user-credentials).
*/}}
{{- define "microservice.messaging.username" -}}
{{- default (include "microservice.fullname" .) .Values.messaging.user.name }}
{{- end }}

{{/*
Prefix of the exchanges and queues of the application; the permissions are restricted to it.
*/}}
{{- define "microservice.messaging.prefix" -}}
{{- default (include "microservice.fullname" .) .Values.messaging.prefix }}
{{- end }}

{{/*
application-messaging.yaml (Spring profile "messaging"), a key of the ExternalSecret "<fullname>-messaging", mounted
in /etc/spring. User name and password are External Secrets template expressions over the Secret that the
Messaging Topology Operator generates; toJson makes them valid YAML scalars.
*/}}
{{- define "microservice.messaging.applicationConfig" -}}
spring:
  rabbitmq:
    host: {{ .Values.messaging.host }}
    port: {{ .Values.messaging.port }}
    virtual-host: {{ .Values.messaging.vhost }}
    username: {{ `{{ .username | toJson }}` }}
    password: {{ `{{ .password | toJson }}` }}
    dynamic: false
{{- end }}
