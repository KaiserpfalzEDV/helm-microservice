{{/*
Name of the CloudNativePG cluster of postgres.enabled: the cluster subchart uses postgres.fullnameOverride, which the
Deployment requires to be "<fullname>-db".
*/}}
{{- define "microservice.postgres.clusterName" -}}
{{- required "postgres.fullnameOverride must be set to the microservice fullname followed by -db" .Values.postgres.fullnameOverride | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Secret of the application user that CloudNativePG generates: postgres.secret.name, by default "<cluster>-app".
*/}}
{{- define "microservice.postgres.secretName" -}}
{{- default (printf "%s-app" (include "microservice.postgres.clusterName" .)) .Values.postgres.secret.name }}
{{- end }}
