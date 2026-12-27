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
Name of a subscription queue: <prefix>.<name>. Call with (dict "root" $ "name" "dcis-events").
*/}}
{{- define "microservice.messaging.subscriptionQueue" -}}
{{- printf "%s.%s" (include "microservice.messaging.prefix" .root) .name }}
{{- end }}

{{/*
Kubernetes name of a Binding of a subscription: <fullname>-<queue>-<kind><index>, kind "b" for a routing key and "r"
for a retry queue. The suffix stays intact when the name is truncated. Call with
(dict "root" $ "queue" "torg-codex.dcis-events" "kind" "b" "index" 0).
*/}}
{{- define "microservice.messaging.subscriptionBindingName" -}}
{{- $suffix := printf "-%s%d" .kind (int .index) -}}
{{- $base := printf "%s-%s" (include "microservice.fullname" .root) (.queue | replace "." "-") | lower | trunc (int (sub 63 (len $suffix))) -}}
{{- printf "%s%s" (regexReplaceAll "-+$" $base "") $suffix }}
{{- end }}

{{/*
Milliseconds of a delay such as "5s", "2m15s", or "1h" (units ms, s, m, h, and d, one or more). Call with the string.
*/}}
{{- define "microservice.messaging.delayMillis" -}}
{{- $units := dict "ms" 1 "s" 1000 "m" 60000 "h" 3600000 "d" 86400000 -}}
{{- $total := 0 -}}
{{- range regexFindAll "[0-9]+(?:ms|s|m|h|d)" . -1 -}}
{{- $number := regexFindAll "^[0-9]+" . 1 | first | int64 -}}
{{- $unit := regexReplaceAll "^[0-9]+" . "" -}}
{{- $total = add $total (mul $number (get $units $unit | int64)) -}}
{{- end -}}
{{- $total -}}
{{- end }}

{{/*
ISO-8601 duration of a delay such as "2m15s" (PT2M15S), which Spring Boot binds to java.time.Duration; its own simple
style ("2m15s") accepts one unit only. Call with the string.
*/}}
{{- define "microservice.messaging.delayIso" -}}
{{- $ms := include "microservice.messaging.delayMillis" . | int64 -}}
{{- $hours := div $ms 3600000 -}}
{{- $minutes := div (mod $ms 3600000) 60000 -}}
{{- $seconds := div (mod $ms 60000) 1000 -}}
{{- $millis := mod $ms 1000 -}}
{{- printf "PT" -}}
{{- if $hours }}{{ $hours }}H{{ end -}}
{{- if $minutes }}{{ $minutes }}M{{ end -}}
{{- if or $seconds $millis }}{{ $seconds }}{{ if $millis }}.{{ printf "%03d" $millis }}{{ end }}S{{ end -}}
{{- end }}

{{/*
Retry of a subscription as JSON: {"enabled": bool, "delays": [...]}. It is enabled for delivery group with deadLetter
unless retry.enabled is false. Default delays: 5s, 26s, 2m15s, 11m35s, and 1h. Call with the subscription.
*/}}
{{- define "microservice.messaging.subscriptionRetry" -}}
{{- $retry := default dict .retry -}}
{{- $enabled := false -}}
{{- if and (eq (default "group" .delivery) "group") (or (not (hasKey . "deadLetter")) .deadLetter) (or (not (hasKey $retry "enabled")) $retry.enabled) -}}
{{- $enabled = true -}}
{{- end -}}
{{- dict "enabled" $enabled "delays" (default (list "5s" "26s" "2m15s" "11m35s" "1h") $retry.delays) | toJson -}}
{{- end }}

{{/*
Stops the rendering with a message that names the value when messaging.subscriptions is invalid: a missing or malformed
name, exchange, or routingKeys, an unknown delivery, deadLetter or maxAge on the wrong delivery, a malformed maxAge, a
duplicate name, a retry that does not fit the subscription or has no valid delay, or a queue or exchange of
messaging.queues and messaging.exchanges with the name of a queue or exchange that the subscription creates itself.
*/}}
{{- define "microservice.messaging.validateSubscriptions" -}}
{{- $seen := dict -}}
{{- $queues := dict -}}
{{- range .Values.messaging.queues }}{{- $_ := set $queues .name true }}{{- end -}}
{{- $exchanges := dict -}}
{{- range .Values.messaging.exchanges }}{{- $_ := set $exchanges .name true }}{{- end -}}
{{- range $i, $sub := .Values.messaging.subscriptions -}}
{{- $at := printf "messaging.subscriptions[%d]" $i -}}
{{- if not (kindIs "map" $sub) }}{{ fail (printf "%s must be a map with name, exchange, and routingKeys" $at) }}{{ end -}}
{{- if not (kindIs "string" $sub.name) }}{{ fail (printf "%s.name is required" $at) }}{{ end -}}
{{- if not (regexMatch "^[a-z0-9]([a-z0-9-]*[a-z0-9])?$" $sub.name) }}{{ fail (printf "%s.name %q must consist of lowercase letters, digits, and dashes, and start and end with a letter or digit" $at $sub.name) }}{{ end -}}
{{- if hasKey $seen $sub.name }}{{ fail (printf "%s.name %q is used twice in messaging.subscriptions" $at $sub.name) }}{{ end -}}
{{- $_ := set $seen $sub.name true -}}
{{- if not (and (kindIs "string" $sub.exchange) $sub.exchange) }}{{ fail (printf "%s.exchange is required (subscription %q)" $at $sub.name) }}{{ end -}}
{{- if not (and (kindIs "slice" $sub.routingKeys) $sub.routingKeys) }}{{ fail (printf "%s.routingKeys must list at least one routing key (subscription %q)" $at $sub.name) }}{{ end -}}
{{- range $sub.routingKeys }}{{- if not (and (kindIs "string" .) .) }}{{ fail (printf "%s.routingKeys must contain non-empty strings only (subscription %q)" $at $sub.name) }}{{ end }}{{- end -}}
{{- $delivery := default "group" $sub.delivery -}}
{{- if not (has $delivery (list "group" "broadcast")) }}{{ fail (printf "%s.delivery %q is unknown: use group or broadcast (subscription %q)" $at $delivery $sub.name) }}{{ end -}}
{{- if and (eq $delivery "broadcast") (hasKey $sub "deadLetter") $sub.deadLetter }}{{ fail (printf "%s.deadLetter is not possible with delivery broadcast: a stream has no dead-lettering (subscription %q)" $at $sub.name) }}{{ end -}}
{{- if and (eq $delivery "group") (hasKey $sub "maxAge") }}{{ fail (printf "%s.maxAge is only for delivery broadcast (subscription %q)" $at $sub.name) }}{{ end -}}
{{- if and (hasKey $sub "maxAge") (not (regexMatch "^[0-9]+[YMDhms]$" (toString $sub.maxAge))) }}{{ fail (printf "%s.maxAge %q must be a number and one unit of Y, M, D, h, m, or s, e.g. 10m (subscription %q)" $at $sub.maxAge $sub.name) }}{{ end -}}
{{- $queue := include "microservice.messaging.subscriptionQueue" (dict "root" $ "name" $sub.name) -}}
{{- if or (hasKey $queues $queue) (hasKey $queues (printf "%s.dlq" $queue)) }}{{ fail (printf "messaging.queues declares %q, which the subscription %q creates itself" $queue $sub.name) }}{{ end -}}
{{- if hasKey $sub "retry" -}}
{{- if not (kindIs "map" $sub.retry) }}{{ fail (printf "%s.retry must be a map with enabled and delays (subscription %q)" $at $sub.name) }}{{ end -}}
{{- if eq $delivery "broadcast" }}{{ fail (printf "%s.retry is only for delivery group: a stream has no dead-lettering (subscription %q)" $at $sub.name) }}{{ end -}}
{{- if and (hasKey $sub "deadLetter") (not $sub.deadLetter) (or $sub.retry.enabled (hasKey $sub.retry "delays")) }}{{ fail (printf "%s.retry needs deadLetter: true, because the retry starts at the dead-letter queue (subscription %q)" $at $sub.name) }}{{ end -}}
{{- if hasKey $sub.retry "delays" -}}
{{- if not (and (kindIs "slice" $sub.retry.delays) $sub.retry.delays) }}{{ fail (printf "%s.retry.delays must list at least one delay, e.g. 5s (subscription %q)" $at $sub.name) }}{{ end -}}
{{- range $sub.retry.delays -}}
{{- if not (and (kindIs "string" .) (regexMatch "^([0-9]+(ms|s|m|h|d))+$" .) (gt (include "microservice.messaging.delayMillis" . | int64) 0)) }}{{ fail (printf "%s.retry.delays contains %v: write a positive delay as a string of numbers with the units ms, s, m, h, or d, e.g. 2m15s (subscription %q)" $at . $sub.name) }}{{ end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- if or (hasKey $exchanges (printf "%s.retry" $queue)) (hasKey $queues (printf "%s.retry.1" $queue)) }}{{ fail (printf "messaging.exchanges or messaging.queues declares a retry resource of the subscription %q, which the chart creates itself" $sub.name) }}{{ end -}}
{{- end -}}
{{- end }}

{{/*
Read permission of the application: its own prefix and, with subscriptions, the source exchanges of the subscriptions
(without those below the prefix). Without subscriptions it is the plain prefix expression.
*/}}
{{- define "microservice.messaging.readPermission" -}}
{{- $prefix := include "microservice.messaging.prefix" . -}}
{{- $own := printf "%s\\..*" ($prefix | regexQuoteMeta) -}}
{{- $exchanges := list -}}
{{- range .Values.messaging.subscriptions -}}
{{- if not (or (hasPrefix (printf "%s." $prefix) .exchange) (has .exchange $exchanges)) }}{{- $exchanges = append $exchanges .exchange }}{{- end -}}
{{- end -}}
{{- if $exchanges -}}
{{- $quoted := list -}}
{{- range $exchanges }}{{- $quoted = append $quoted (regexQuoteMeta .) }}{{- end -}}
{{- printf "^(%s|%s)$" $own (join "|" $quoted) -}}
{{- else -}}
{{- printf "^%s" $own -}}
{{- end -}}
{{- end }}

{{/*
Arguments of the queue of a subscription: the defaults of its delivery, overridden by queueArguments. Group queues
dead-letter through the default exchange to "<queue>.dlq" (deadLetter, default true). Broadcast queues are streams with
the retention x-max-age (maxAge, default 1h) and small segments (10 MB), because a stream drops only whole segments.
Call with (dict "root" $ "sub" . "queue" "torg-codex.dcis-events"); the result is YAML.
*/}}
{{- define "microservice.messaging.subscriptionQueueArguments" -}}
{{- $args := dict -}}
{{- if eq (default "group" .sub.delivery) "broadcast" -}}
{{- $_ := set $args "x-max-age" (default "1h" .sub.maxAge | toString) -}}
{{- $_ := set $args "x-stream-max-segment-size-bytes" 10000000 -}}
{{- else if or (not (hasKey .sub "deadLetter")) .sub.deadLetter -}}
{{- $_ := set $args "x-dead-letter-exchange" "" -}}
{{- $_ := set $args "x-dead-letter-routing-key" (printf "%s.dlq" .queue) -}}
{{- end -}}
{{- range $key, $value := .sub.queueArguments }}{{- $_ := set $args $key $value }}{{- end -}}
{{- toYaml $args -}}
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
{{- $subscriptions := default (list) .Values.messaging.subscriptions }}
{{- if $subscriptions }}
{{- $prefix := include "microservice.messaging.prefix" . }}
{{- $stream := default dict .Values.messaging.stream }}
{{- $broadcast := false }}
{{- range $subscriptions }}{{- if eq (default "group" .delivery) "broadcast" }}{{- $broadcast = true }}{{- end }}{{- end }}
{{- if $broadcast }}
{{- /* Streams use the RabbitMQ stream protocol; user, password, and virtual host fall back to spring.rabbitmq. */}}
    stream:
      host: {{ default .Values.messaging.host $stream.host }}
      port: {{ default 5552 $stream.port }}
{{- end }}
  cloud:
    stream:
      bindings:
{{- range $subscriptions }}
{{- $queue := include "microservice.messaging.subscriptionQueue" (dict "root" $ "name" .name) }}
        {{ .name }}-in-0:
          destination: {{ .exchange | quote }}
          group: {{ $queue | quote }}
{{- end }}
      rabbit:
        bindings:
{{- range $subscriptions }}
          {{ .name }}-in-0:
            consumer:
              declare-exchange: false
              bind-queue: false
              queue-name-group-only: true
              auto-bind-dlq: false
{{- if eq (default "group" .delivery) "broadcast" }}
              container-type: stream
{{- end }}
{{- end }}
torg:
  events:
    subscriptions:
{{- range $subscriptions }}
      {{ .name }}:
        exchange: {{ .exchange | quote }}
        delivery: {{ default "group" .delivery }}
        queue: {{ include "microservice.messaging.subscriptionQueue" (dict "root" $ "name" .name) | quote }}
        routing-keys:
{{- range .routingKeys }}
          - {{ . | quote }}
{{- end }}
{{- if and (eq (default "group" .delivery) "group") (or (not (hasKey . "deadLetter")) .deadLetter) }}
{{- $queue := include "microservice.messaging.subscriptionQueue" (dict "root" $ "name" .name) }}
{{- $retry := include "microservice.messaging.subscriptionRetry" . | fromJson }}
        dead-letter-queue: {{ printf "%s.dlq" $queue | quote }}
        retry:
          enabled: {{ $retry.enabled }}
{{- if $retry.enabled }}
          exchange: {{ printf "%s.retry" $queue | quote }}
          queue-prefix: {{ printf "%s.retry." $queue | quote }}
          delays:
{{- range $retry.delays }}
            - {{ include "microservice.messaging.delayIso" . | quote }}
{{- end }}
{{- end }}
{{- end }}
{{- end }}
{{- end }}
{{- end }}
