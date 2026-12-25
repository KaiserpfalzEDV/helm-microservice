{{/*
application-k8s.yaml (Spring profile "k8s"), the key of the ConfigMap "<fullname>-k8s", mounted in /etc/spring: the
settings every microservice needs in Kubernetes. Without secrets, so a ConfigMap; a change rolls out the Deployment
(checksum annotation).
*/}}
{{- define "microservice.k8s.applicationConfig" -}}
# Profile "k8s": settings of the microservice in Kubernetes, written by the microservice Helm chart.
server:
  # Finish running requests when Kubernetes stops the pod.
  shutdown: graceful
  request:
    header:
      forwarded:
        # The ingress sets X-Forwarded-*: redirects and generated links use the public scheme, host, and port.
        strategy: framework
management:
  server:
    # Management endpoints (probes, metrics, shutdown) always on their own port, never on the application port
    # (metrics.port with metrics.enabled, otherwise 8081).
    port: {{ include "microservice.managementPort" . }}
  endpoint:
    shutdown:
      # Only the Configuration Watcher (serviceAccount.configurationWatcher.enabled) may restart the application.
      access: {{ ternary "unrestricted" "none" (.Values.serviceAccount.configurationWatcher.enabled | default false) }}
  endpoints:
    web:
      exposure:
        include:
          - health
          - info
          - metrics
          - prometheus
          - shutdown
{{- end }}
