{{/*
Secret with the JDBC URL and the credentials of the db-update job: dbUpdate.database.secretName, by default the
application Secret of the cluster of postgres.enabled, otherwise "<fullname>-app".
*/}}
{{- define "microservice.dbUpdate.secretName" -}}
{{- if .Values.dbUpdate.database.secretName }}
{{- .Values.dbUpdate.database.secretName }}
{{- else if .Values.postgres.enabled }}
{{- include "microservice.postgres.secretName" . }}
{{- else }}
{{- printf "%s-app" (include "microservice.fullname" .) }}
{{- end }}
{{- end }}

{{/*
Argo CD hook phase of the job: dbUpdate.hook, by default Sync when this chart creates the cluster (postgres.enabled),
because a PreSync hook runs before the cluster exists, and PreSync for a database outside of the release.
*/}}
{{- define "microservice.dbUpdate.hook" -}}
{{- $hook := .Values.dbUpdate.hook | default (ternary "Sync" "PreSync" (eq .Values.postgres.enabled true)) }}
{{- if not (has $hook (list "PreSync" "Sync")) }}
{{- fail (printf "dbUpdate.hook must be \"\", \"PreSync\", or \"Sync\", not %q" $hook) }}
{{- end }}
{{- if and (eq $hook "PreSync") .Values.postgres.enabled .Values.postgres.extensions }}
{{- fail "dbUpdate.hook PreSync does not work with postgres.extensions: the job would wait for extensions that Argo CD requests only after the job. Use Sync or leave dbUpdate.hook empty" }}
{{- end }}
{{- $hook }}
{{- end }}

{{/*
A sync wave as integer. Argument: list of the name of the value and the value.
*/}}
{{- define "microservice.dbUpdate.integerWave" -}}
{{- $wave := index . 1 | toString }}
{{- if not (regexMatch "^-?[0-9]+$" $wave) }}
{{- fail (printf "%s must be an integer, not %q" (index . 0) $wave) }}
{{- end }}
{{- int $wave }}
{{- end }}

{{/*
Argo CD sync wave of the job: dbUpdate.syncWave. The default for a Sync hook with postgres.enabled is the wave after the
cluster (0) and the Database resource (postgres.extensionsSyncWave); otherwise there is none (empty).
*/}}
{{- define "microservice.dbUpdate.syncWave" -}}
{{- $wave := .Values.dbUpdate.syncWave | toString }}
{{- if and .Values.postgres.enabled (eq (include "microservice.dbUpdate.hook" .) "Sync") }}
{{- $before := max 0 (include "microservice.dbUpdate.integerWave" (list "postgres.extensionsSyncWave" .Values.postgres.extensionsSyncWave) | int) | int }}
{{- if eq $wave "" }}
{{- add $before 1 }}
{{- else }}
{{- $minimum := ternary $before 0 (gt (len .Values.postgres.extensions) 0) }}
{{- if le (include "microservice.dbUpdate.integerWave" (list "dbUpdate.syncWave" $wave) | int) $minimum }}
{{- fail (printf "dbUpdate.syncWave %s must be higher than %d: the cluster (wave 0) and the Database resource of postgres.extensions (postgres.extensionsSyncWave) come before the job" $wave $minimum) }}
{{- end }}
{{- $wave }}
{{- end }}
{{- else if ne $wave "" }}
{{- include "microservice.dbUpdate.integerWave" (list "dbUpdate.syncWave" $wave) }}
{{- end }}
{{- end }}

{{/*
Annotation of the resources that must wait for the job: the application itself, and the ExternalSecrets that read
Secrets of operators. With a Sync hook, they come one wave after the job. A PreSync hook runs before them anyway, so
there is no annotation (empty).
*/}}
{{- define "microservice.dbUpdate.applicationWave" -}}
{{- if .Values.dbUpdate.enabled }}
{{- if eq (include "microservice.dbUpdate.hook" .) "Sync" -}}
argocd.argoproj.io/sync-wave: {{ add (include "microservice.dbUpdate.syncWave" . | default "0" | int) 1 | toString | quote }}
{{- end }}
{{- end }}
{{- end }}

{{/*
Query of the init container for the extensions of postgres.extensions that the database does not have in the wanted
schema and version. Empty without extensions and for a Secret that does not belong to the cluster of this release.
*/}}
{{- define "microservice.dbUpdate.missingExtensionsSql" -}}
{{- if .Values.postgres.enabled }}
{{- if eq (include "microservice.dbUpdate.secretName" .) (include "microservice.postgres.secretName" .) }}
{{- $rows := list }}
{{- range .Values.postgres.extensions }}
{{- if ne (default "present" .ensure) "absent" }}
{{- $rows = append $rows (printf "('%s', '%s', '%s')" .name (toString .schema) (default "" .version | toString | replace "'" "''")) }}
{{- end }}
{{- end }}
{{- with $rows -}}
SELECT coalesce(string_agg(concat_ws(' ', w.name, nullif(w.version, ''), 'in schema', w.schema), ', ' ORDER BY w.name), '')
  FROM (VALUES {{ join ", " . }}) AS w (name, schema, version)
  WHERE NOT EXISTS (SELECT 1 FROM pg_extension e JOIN pg_namespace n ON n.oid = e.extnamespace
    WHERE e.extname = w.name AND n.nspname = w.schema AND (w.version = '' OR e.extversion = w.version))
{{- end }}
{{- end }}
{{- end }}
{{- end }}
