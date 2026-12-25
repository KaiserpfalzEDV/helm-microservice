{{/*
application-discord-auth.yaml (Spring profile "discord-auth"): sign-in with Discord as OAuth2 client registration and
provider "discord". Client id and secret are External Secrets template expressions over Bitwarden.
*/}}
{{- define "microservice.discordAuth.applicationConfig" -}}
{{- $auth := .Values.discord.auth -}}
# Profile "discord-auth": sign-in with Discord (OAuth2 authorization code), written by the microservice Helm chart.
spring:
  security:
    oauth2:
      client:
        registration:
          discord:
            provider: discord
            client-name: Discord
            client-id: {{ `{{ .clientId | toJson }}` }}
            client-secret: {{ `{{ .clientSecret | toJson }}` }}
            # Discord expects the client credentials in the form body ("post" before Spring Security 6).
            client-authentication-method: client_secret_post
            authorization-grant-type: authorization_code
            redirect-uri: {{ $auth.redirectUri | default "{baseUrl}/login/oauth2/code/discord" | quote }}
            scope:
              {{- range $auth.scopes }}
              - {{ . | quote }}
              {{- end }}
        provider:
          discord:
            authorization-uri: https://discord.com/oauth2/authorize
            token-uri: https://discord.com/api/oauth2/token
            user-info-uri: https://discord.com/api/users/@me
            user-name-attribute: username
      {{- if include "microservice.sso.jwtByDiscord" . }}
      # Discord issues opaque tokens without JWKS: the bearer tokens of the API come from the SSO (sso.enabled and
      # sso.jwtIDP "discord"); their audience is the client id of the SSO.
      resourceserver:
        jwt:
          issuer-uri: {{ required "sso.issuerUri must be set when sso.enabled is true" .Values.sso.issuerUri | quote }}
          audiences:
            - {{ `{{ .ssoClientId | toJson }}` }}
      {{- end }}
{{- end }}
