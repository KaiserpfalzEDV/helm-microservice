{{/*
application-smtp.yaml (Spring profile "smtp"): the Spring Boot mail sender (spring.mail.*). User name and password are
External Secrets template expressions over Bitwarden, written with toJson: a JSON string is a valid YAML scalar with
every character escaped.
*/}}
{{- define "microservice.smtp.applicationConfig" -}}
{{- $port := int .Values.smtp.port -}}
spring:
  mail:
    host: {{ required "smtp.host must be set when smtp.enabled is true" .Values.smtp.host | quote }}
    port: {{ $port }}
    protocol: smtp
    default-encoding: UTF-8
    username: {{ `{{ .username | toJson }}` }}
    password: {{ `{{ .password | toJson }}` }}
    properties:
      "[mail.smtp.auth]": true
      {{- if eq $port 465 }}
      # Port 465: implicit TLS (SMTPS).
      "[mail.smtp.ssl.enable]": true
      {{- else }}
      # Port 587 and others: STARTTLS, mandatory, never plain text.
      "[mail.smtp.starttls.enable]": true
      "[mail.smtp.starttls.required]": true
      {{- end }}
      {{- with .Values.smtp.fromAddress }}
      # mail.from: the default From address of Jakarta Mail ("Name <address>" is allowed).
      "[mail.from]": {{ . | quote }}
      {{- end }}
{{- end }}
