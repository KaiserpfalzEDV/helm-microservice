{{/*
application-discord-bot.yaml (Spring profile "discord-bot"): the Discord bot (interactions endpoint and bot REST API).
Application id, public key, and token are External Secrets template expressions over Bitwarden.
*/}}
{{- define "microservice.discordBot.applicationConfig" -}}
# Profile "discord-bot": the Discord bot, written by the microservice Helm chart.
discord:
  bot:
    enabled: true
    application-id: {{ `{{ .applicationId | toJson }}` }}
    # Verifies the signatures of the interactions that Discord sends.
    public-key: {{ `{{ .publicKey | toJson }}` }}
    bot-token: {{ `{{ .token | toJson }}` }}
{{- end }}
