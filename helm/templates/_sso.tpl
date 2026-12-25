{{/*
Identity provider whose tokens the JWT resource server accepts when both sso.enabled and discord.auth.enabled want to
configure it: "sso" (default) writes it into application-sso.yaml, "discord" into application-discord-auth.yaml.
Fails for every other value.
*/}}
{{- define "microservice.sso.jwtIDP" -}}
{{- $idp := .Values.sso.jwtIDP | default "sso" }}
{{- if not (has $idp (list "sso" "discord")) }}
{{- fail (printf "sso.jwtIDP must be \"sso\" or \"discord\", not %q" $idp) }}
{{- end }}
{{- $idp }}
{{- end }}

{{/*
"true" when application-sso.yaml configures the JWT resource server: sso.jwtIDP is "sso", or discord.auth is off.
*/}}
{{- define "microservice.sso.jwtBySso" -}}
{{- if or (eq (include "microservice.sso.jwtIDP" .) "sso") (not .Values.discord.auth.enabled) }}true{{ end }}
{{- end }}

{{/*
"true" when application-discord-auth.yaml configures the JWT resource server: sso.enabled and sso.jwtIDP "discord".
*/}}
{{- define "microservice.sso.jwtByDiscord" -}}
{{- if and .Values.sso.enabled (eq (include "microservice.sso.jwtIDP" .) "discord") }}true{{ end }}
{{- end }}

{{/*
application-sso.yaml (Spring profile "sso"): sign-in with the OpenID Connect provider "sso" as OAuth2 client
registration, the JWT resource server (see microservice.sso.jwtBySso), and kp.sso.roles-claim, kp.sso.groups-claim,
and kp.sso.role-group-parent that the applications read. Client id and secret are External Secrets template expressions over
Bitwarden, written with toJson. The audience of the resource server is the client id.
*/}}
{{- define "microservice.sso.applicationConfig" -}}
{{- $sso := .Values.sso -}}
{{- $issuer := required "sso.issuerUri must be set when sso.enabled is true" $sso.issuerUri -}}
{{- if contains "/" ($sso.roleGroupParent | default "") }}
{{- fail (printf "sso.roleGroupParent must be a group name without slashes, not %q" $sso.roleGroupParent) }}
{{- end -}}
# Profile "sso": sign-in with OpenID Connect, written by the microservice Helm chart.
spring:
  security:
    oauth2:
      client:
        registration:
          sso:
            provider: sso
            client-id: {{ `{{ .clientId | toJson }}` }}
            client-secret: {{ `{{ .clientSecret | toJson }}` }}
            {{- with $sso.clientAuthenticationMethod }}
            client-authentication-method: {{ . | quote }}
            {{- end }}
            authorization-grant-type: {{ $sso.authorizationGrantType | default "authorization_code" | quote }}
            redirect-uri: {{ $sso.redirectUri | default "{baseUrl}/login/oauth2/code/sso" | quote }}
            scope:
              {{- range $sso.scopes }}
              - {{ . | quote }}
              {{- end }}
        provider:
          sso:
            issuer-uri: {{ $issuer | quote }}
            {{- with $sso.userNameAttribute }}
            user-name-attribute: {{ . | quote }}
            {{- end }}
      {{- if include "microservice.sso.jwtBySso" . }}
      # Bearer tokens of the API: issued by the same provider for this client (sso.jwtIDP "sso").
      resourceserver:
        jwt:
          issuer-uri: {{ $issuer | quote }}
          audiences:
            - {{ `{{ .clientId | toJson }}` }}
      {{- end }}
{{- if or $sso.rolesAttribute $sso.groupsAttribute $sso.roleGroupParent }}
kp:
  sso:
    {{- with $sso.rolesAttribute }}
    # Path of the claim with the roles, segments separated by dots (sso.rolesAttribute).
    roles-claim: {{ . | quote }}
    {{- end }}
    {{- with $sso.groupsAttribute }}
    # Claim with the groups (sso.groupsAttribute).
    groups-claim: {{ . | quote }}
    {{- end }}
    {{- with $sso.roleGroupParent }}
    # Parent group of the role groups (sso.roleGroupParent): the applications read only the exact paths
    # /<parent>/<role>.
    role-group-parent: {{ . | quote }}
    {{- end }}
{{- end }}
{{- end }}
