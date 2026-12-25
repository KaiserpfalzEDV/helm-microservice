{{/*
Checks encryption.currentKey and encryption.keys and fails on the first error: every key needs a unique id of 1 to 32
characters [A-Za-z0-9_-] and a vaultKey (Bitwarden UUID), and currentKey must be one of the ids.
*/}}
{{- define "microservice.encryption.validate" -}}
{{- $enc := .Values.encryption }}
{{- $ids := list }}
{{- range $enc.keys }}
{{- if not (regexMatch "^[A-Za-z0-9_-]{1,32}$" (toString (.id | default ""))) }}
{{- fail (printf "encryption.keys[].id must be 1 to 32 characters [A-Za-z0-9_-], not %q" (toString (.id | default ""))) }}
{{- end }}
{{- if has .id $ids }}
{{- fail (printf "encryption.keys[].id %q is used twice" .id) }}
{{- end }}
{{- $ids = append $ids .id }}
{{- if not .vaultKey }}
{{- fail (printf "encryption.keys[] %q needs a vaultKey (Bitwarden UUID)" .id) }}
{{- end }}
{{- end }}
{{- $current := required "encryption.currentKey must be set when encryption.enabled is true" $enc.currentKey }}
{{- if not (has $current $ids) }}
{{- fail (printf "encryption.currentKey %q must be the id of one of encryption.keys" $current) }}
{{- end }}
{{- end }}

{{/*
Keys of the ExternalSecret "<fullname>-encryption" as (list <secretKey> <Bitwarden UUID> <name of the value>).
*/}}
{{- define "microservice.encryption.secretKeys" -}}
{{- $keys := list }}
{{- range .Values.encryption.keys }}
{{- $keys = append $keys (list (printf "key.%s" .id) .vaultKey (printf "encryption.keys[%s].vaultKey" .id)) }}
{{- end }}
{{- toJson $keys }}
{{- end }}

{{/*
application-encryption.yaml (Spring profile "encryption"): torg.encryption.current-key and torg.encryption.keys.<id>
(Base64 of 32 bytes, AES-256-GCM). The key ids stand in brackets, so that Spring keeps them unchanged as map keys
(without brackets it drops characters such as "_"). The keys are External Secrets template expressions, written with
toJson.
*/}}
{{- define "microservice.encryption.applicationConfig" -}}
# Profile "encryption": keys of the field encryption, written by the microservice Helm chart.
torg:
  encryption:
    current-key: {{ .Values.encryption.currentKey | quote }}
    keys:
      {{- range .Values.encryption.keys }}
      {{ printf "[%s]" .id | quote }}: {{ printf "{{ index . %q | toJson }}" (printf "key.%s" .id) }}
      {{- end }}
{{- end }}
