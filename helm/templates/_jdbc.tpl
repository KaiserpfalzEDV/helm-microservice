{{/*
"true" when the application gets the Spring profile "jdbc" (postgres.enabled and postgres.injectEnvironment).
*/}}
{{- define "microservice.jdbc.enabled" -}}
{{- if and .Values.postgres.enabled .Values.postgres.injectEnvironment }}true{{ end }}
{{- end }}

{{/*
Name of the ExternalSecret and Secret with application-jdbc.yaml.
*/}}
{{- define "microservice.jdbc.fullname" -}}
{{- printf "%s-jdbc" (include "microservice.fullname" .) | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
application-jdbc.yaml (Spring profile "jdbc"), a key of the ExternalSecret "<fullname>-jdbc", mounted at
/etc/spring. Host, port, database, user name, and password are External Secrets template expressions over the
Secret that CloudNativePG generates; toJson makes them valid YAML scalars.
*/}}
{{- define "microservice.jdbc.applicationConfig" -}}
{{- $cluster := include "microservice.postgres.clusterName" . }}
{{- $lazy := .Values.postgres.lazyConnections | default "" }}
{{- if not (has $lazy (list "" "-r" "-ro")) }}
{{- fail (printf "postgres.lazyConnections must be \"\", \"-r\", or \"-ro\", not %q" $lazy) }}
{{- end -}}
# Profile "jdbc": the PostgreSQL cluster "{{ $cluster }}" (CloudNativePG), written by the microservice Helm chart.
spring:
  datasource:
    url: {{ `{{ printf "jdbc:postgresql://%s:%s/%s" .host .port .dbname | toJson }}` }}
    username: {{ `{{ .username | toJson }}` }}
    password: {{ `{{ .password | toJson }}` }}
    {{- if $lazy }}
    # Lazy connections (postgres.lazyConnections): a transaction takes its connection only when it runs its first
    # statement, so that read-only transactions can use the read-only pool.
    connection-fetch: lazy
    {{- end }}
{{- if $lazy }}
readonly:
  # Read-only data source on the CloudNativePG service "{{ $cluster }}{{ $lazy }}": "-r" reaches every instance (the
  # primary serves the reads without a replica), "-ro" the replicas only.
  datasource:
    enabled: true
    target: {{ ternary "replica" "any" (eq $lazy "-ro") }}
    url: {{ printf "{{ printf \"jdbc:postgresql://%%s:%%s/%%s\" %q .port .dbname | toJson }}" (printf "%s%s" $cluster $lazy) }}
{{- end }}
{{- end }}
