# Microservice Helm Chart

## Abstract

A helm chart for microservices.

## PostgreSQL

Set `postgres.enabled: true` and set `postgres.fullnameOverride` to the
microservice's full name followed by `-db` for each release. The upstream
chart does not evaluate Helm templates in `fullnameOverride`.

The default cluster has one instance and initializes an `app` database owned
by the role `app`. CloudNativePG generates the password in the `<cluster>-app`
Secret. The role is no superuser (`postInitApplicationSQL` is empty), and the
cluster has no superuser account (`postgres.cluster.enableSuperuserAccess:
false`, so no Secret `<cluster>-superuser`). The microservice and the
db-update job use `app`. Changing the bootstrap owner requires updating the
initialization SQL. Bootstrap settings apply only when the cluster is first
created; an existing cluster keeps its roles, see the runbook in
`docs/modules/ROOT/pages/configuration/postgresql.adoc`.

`postgres.extensions` (default empty, no resource) lists extensions, such as
the untrusted `vector` and `postgis`: the chart renders a CloudNativePG
`Database` resource `<cluster>-<database>-extensions` for the existing
database (`name`, `schema` (required), optional `version`, `ensure`; the schema
is created with the owner `postgres`, the application role gets `USAGE` and no
`CREATE`: whoever can create objects there could plant functions that the
superuser runs in CREATE/ALTER EXTENSION; needs CloudNativePG 1.31), and the
operator creates the extensions as the server's superuser. `public`, the schema
named like the role, and the Liquibase schemas of the application are
rejected. The reclaim policy is `retain`: deleting
the resource never drops the database. The Postgres image must contain the
extension. Argo CD applies the resource in the wave
`postgres.extensionsSyncWave` (default `"1"`), before the db-update job, see
[Database update](#database-update). Run the checks with
`bash helm/tests/render-postgres-extensions.sh`.

With `postgres.injectEnvironment: true` (default), the application gets the
profile `jdbc`: External Secrets builds the `Secret` `<fullname>-jdbc` with
`application-jdbc.yaml` from `<cluster>-app` (keys `host`, `port`, `dbname`,
`username`, and `password`) and refreshes it every
`secrets.defaultRefreshInterval`. The file sets `spring.datasource.url`
(`jdbc:postgresql://<host>:<port>/<dbname>`), `spring.datasource.username`,
and `spring.datasource.password`; it is mounted in `/etc/spring`, see
[Spring configuration files](#spring-configuration-files) and
[Secret reader](#secret-reader). The db-update job still reads `<cluster>-app`
directly: it runs before Argo CD creates the `ExternalSecret`.

`postgres.lazyConnections` (default `""`, off) prepares a read-only data
source. With `"-r"` or `"-ro"`, `application-jdbc.yaml` also sets
`spring.datasource.connection-fetch: lazy` and `readonly.datasource` with
`enabled: true`, the `target`, and the `url` of the CloudNativePG service
`<cluster>-r` or `<cluster>-ro`:

| `postgres.lazyConnections` | Service | `target` | Reads without a replica |
|---|---|---|---|
| `""` | ./. | ./. | no read-only pool, all transactions on the primary |
| `"-r"` | `<cluster>-r` (every instance) | `any` | served by the primary |
| `"-ro"` | `<cluster>-ro` (replicas only) | `replica` | fail |

Other values stop the rendering.

### Network access

The `NetworkPolicy` `<fullname>-postgres` (`cnpg.networkPolicy.enabled`,
default `true`) restricts the cluster's pods:

| Port | Admitted |
|---|---|
| 5432 (PostgreSQL) | the application pods of the release, the db-update job (with `dbUpdate.enabled`), `cnpg.networkPolicy.extraClients`, the CloudNativePG operator, and the cluster's own pods (replication) |
| 8000 (instance manager status) | the operator (`cnpg.operator.namespace`, `cnpg.operator.podLabels`) and the cluster's own pods |
| 9187 (metrics, with monitoring) | the Prometheus pods (`monitor.scraperPodLabels` in `monitor.namespace`) |

The kubelet's probes come from the node, which the CNI admits without a rule
(Cilium: `allow-localhost`). Egress stays open: the instance manager talks to
the Kubernetes API and, with backups, to the object store. Every other client
of the database needs an entry in `cnpg.networkPolicy.extraClients`.

### Monitoring and alerts

`postgres.cluster.monitoring.enabled: true` makes the cluster subchart create
the `PodMonitor` `<cluster>-cluster-podmonitor`. With `monitor.enabled`, this
chart adds the `PrometheusRule` `<fullname>-postgres` with two groups:

* The CloudNativePG default alerts. They are copies of the subchart's rules
  (`files/cnpg-prometheus-rules`, Apache License 2.0), because a chart cannot
  compute its subchart's values: `CNPGClusterHACritical` and
  `CNPGClusterHAWarning` are left out only for a single instance, where they
  always fire. The chart renders both HA alerts itself with the pod selector of
  the cluster, because the subchart's rules select every cluster of the
  namespace. `postgres.cluster.monitoring.prometheusRule.excludeRules` leaves
  out more. The subchart's own `PrometheusRule` must stay disabled.
* This chart's alerts, each for 5 minutes unless stated otherwise. The pods
  are the current replicas of the `HorizontalPodAutoscaler` with
  `autoscaling.enabled`, otherwise `replicaCount`; without autoscaling the
  connection alerts exist only above two or three replicas. The connections
  are those of the bootstrap owner to the bootstrap database
  (`postgres.cluster.initdb`); without any, they count as 0.

| Alert | Severity | Condition |
|---|---|---|
| `PostgresConnectionsBelowPods` | warning | more than two pods, connections below pods × `cnpg.alerts.minConnectionsPerPod` (pool minimum, default `1`) |
| `PostgresSingleClientConnection` | critical | more than three pods, connections at most `minConnectionsPerPod` |
| `PostgresConnectionCapacity` | warning | maximum pods (HPA maximum or `replicaCount`) × `cnpg.alerts.maxConnectionsPerPod` (pool size, default `10`) reaches 90 % of `max_connections` |
| `PostgresLongTransaction` | warning | a transaction open longer than `cnpg.alerts.longTransactionSeconds` (default `300`) |
| `PostgresDeadlocks` | warning | deadlocks in the bootstrap database in the last 15 minutes |
| `PostgresXidAgeHigh` | warning | transaction id age above `cnpg.alerts.xidAgeWarning` (1 billion) |
| `PostgresXidWraparound` | critical | transaction id age above `cnpg.alerts.xidAgeCritical` (1.5 billion) |
| `PostgresBackupFailed` | warning | with backups: the newest backup attempt failed |
| `PostgresBackupTooOld` | warning | with backups: the newest successful backup is older than `cnpg.alerts.backupMaxAgeHours` (default `26`) |
| `PostgresBackupTooOldCritical` | critical | with backups: older than twice that age |
| `PostgresNoBackup` | warning | with backups: no successful backup for `backupMaxAgeHours` |
| `PostgresWalArchivingFailing` | critical | with backups: the newest WAL archiving attempt failed, for 10 minutes |

The backup alerts exist only with `postgres.backups.enabled`. They read the
metrics of the backup method: `barman_cloud_cloudnative_pg_io_*` for
`postgres.backups.method: plugin` (Barman Cloud plugin), otherwise
`cnpg_collector_*`. WAL archiving is read from `pg_stat_archiver` for both.

Run the rendering checks with `bash helm/tests/render-postgres.sh`
from the repository root.

## Spring configuration files

Every Spring configuration file that the chart mounts is a file in the
directory `/etc/spring`. One projected volume `spring-config` collects them
from their ConfigMap and Secrets, without `subPath`, so updates of the sources
reach the pod. The Deployment sets `SPRING_CONFIG_ADDITIONAL_LOCATION` to
`file:/etc/spring/` and lists the profiles in one `SPRING_PROFILES_INCLUDE`:

| File in `/etc/spring` | Profile | Source |
|---|---|---|
| `application.<applicationConfig.type>` | ./. | `ConfigMap` `<fullname>-application-config` (`applicationConfig`) |
| `application-k8s.yaml` | `k8s` | `ConfigMap` `<fullname>-k8s` (always) |
| `application-jdbc.yaml` | `jdbc` | `Secret` `<fullname>-jdbc` (`postgres.enabled` and `postgres.injectEnvironment`) |
| `application-redis.yaml` | `redis` | `Secret` `<fullname>-redis` (`redis`) |
| `application-messaging.yaml` | `messaging` | `Secret` `<fullname>-messaging` (`messaging`) |
| `application-smtp.yaml` | `smtp` | `Secret` `<fullname>-smtp` (`smtp`) |
| `application-sso.yaml` | `sso` | `Secret` `<fullname>-sso` (`sso`) |
| `application-encryption.yaml` | `encryption` | `Secret` `<fullname>-encryption` (`encryption`) |
| `application-discord-auth.yaml` | `discord-auth` | `Secret` `<fullname>-discord-auth` (`discord.auth`) |
| `application-discord-bot.yaml` | `discord-bot` | `Secret` `<fullname>-discord-bot` (`discord.bot`) |

Additional locations add to the default locations: the `application.yaml` in
the application jar is still read, and the mounted files override it. The
Secrets are created by External Secrets and labelled for the Configuration
Watcher, which restarts the application after a change.

The profile `k8s` is always active and comes first, so that the other
profiles override it. `application-k8s.yaml` holds the settings every
microservice needs in Kubernetes:

* `server.shutdown: graceful` and
  `server.request.header.forwarded.strategy: framework` (the ingress sets
  `X-Forwarded-*`).
* `management.server.port`: always set, so the Actuator never runs on the
  application port; `metrics.port` with `metrics.enabled`, otherwise `8081`.
  The probes use this port.
* `management.endpoint.shutdown.access`: `unrestricted` with
  `serviceAccount.configurationWatcher.enabled`, otherwise `none`.
* `management.endpoints.web.exposure.include`: `health`, `info`, `metrics`,
  `prometheus`, and `shutdown`.

The Configuration Watcher ignores ConfigMaps, so the pod annotation
`checksum/spring-k8s` rolls out the Deployment when the file changes.
Application-specific settings, such as further config tree imports, stay in
the application's own `application-k8s.yaml`; the mounted file overrides only
the keys it sets.

### Secret reader

The profiles `jdbc` and `messaging` take their credentials from Secrets that
operators generate in the namespace of the release: CloudNativePG writes
`<cluster>-app` (`postgres.secret.name`), the RabbitMQ Messaging Topology
Operator writes `<user>-user-credentials`. External Secrets reads them through
the `SecretStore` `<fullname>-secret-reader` with the Kubernetes provider. The
store signs in as the `ServiceAccount` `<fullname>-secret-reader`. Its `Role`
may only `get` exactly these Secrets, plus `selfsubjectrulesreviews`, which
External Secrets needs to validate the store. The chart creates the secret
reader only when one of the two profiles is enabled.

## Redis session store

Set `redis.enabled: true` to run a single-node Redis for Spring Session next to
the microservice. It needs the OT-Container-Kit redis-operator and External
Secrets Operator (Password generator) in the cluster, and the application needs
`spring-boot-starter-session-data-redis`. The chart creates:

* `Redis` `<fullname>-redis` with the Service `<fullname>-redis`, labelled
  `app.kubernetes.io/component: session-store`. Data lives on a
  `redis.storage.size` volume (`redis.storage.storageClassName`); without
  storage, sessions are lost when Redis restarts.
* `Secret` `<fullname>-redis`, generated by an `ExternalSecret` from a
  `Password` generator: `user.acl` for Redis and `application-redis.yaml` for
  the application. It is labelled for the Configuration Watcher.
  `application-redis.yaml` sets the connection (`spring.data.redis.host`,
  `port`, `username`, the generated `password`), disables Spring Data Redis
  repositories (the ACL user may only use the session keys), and configures
  Spring Session: `namespace` (`redis.sessionNamespace`),
  `repository-type: default`, and from `redis.session` the
  `filter-dispatcher-types` (default `request, error`, without `async`), the
  `save-mode` (default `on-set-attribute`), and the `flush-mode` (default
  `on-save`).
* `ConfigMap` `<fullname>-redis-config` with `redis-additional.conf`, which
  Redis includes at start: `maxmemory` (`redis.maxMemory`, default `150mb`,
  about 60 % of the default memory limit of 256 MiB; the rest covers fork
  copy-on-write of persistence, fragmentation, and buffers) and
  `maxmemory-policy` (`redis.maxMemoryPolicy`, default `noeviction`: a full
  Redis rejects writes instead of dropping sessions). Change `redis.maxMemory`
  together with `redis.resources.limits.memory`; Redis restarts by itself (see
  below).
* `NetworkPolicy` `<fullname>-redis`: only the
  application pods of the release reach Redis, on TCP port 6379. With the
  exporter, the Prometheus pods (`monitor.scraperPodLabels`, default
  `app.kubernetes.io/name: prometheus`) in `monitor.namespace` (default
  `monitoring`) reach the metrics port 9121. The db-update job, the
  Configuration Watcher, other releases in the namespace, and other namespaces
  are refused. The Redis pod opens no connections, so all egress is denied.
  The kubelet's TCP probes come from the node, which the CNI admits without a
  rule (Cilium: `allow-localhost`). NetworkPolicies are additive, so no other
  policy may select the Redis pod with broader rules.
* Redis metrics (`redis.exporter.enabled`, default `true`):
  the `redis_exporter` sidecar in the Redis pod on port 9121. It signs in as
  its own ACL user (`redis.exporter.username`, default
  `<redis username>-exporter`) with a second generated password (`Password`
  `<fullname>-redis-exporter`, key `exporter.password` in the Secret). This
  user may read no keys and run only the commands in
  `redis.exporter.commands`. The exporter needs only `INFO`, which also
  reports `maxmemory`, and skips the metrics of every other command that the
  ACL refuses. `SLOWLOG GET` (returns command arguments such as session ids)
  and `CONFIG GET` (returns the whole configuration) are not granted. The
  exporter's `/scrape?target=<address>` endpoint is disabled, because it would
  connect to any address with the exporter's credentials. With
  `monitor.enabled`, the `PodMonitor` `<fullname>-redis` scrapes it every
  `redis.exporter.interval`, with the job label `<fullname>-redis`.
* Redis alerts (with the exporter and `monitor.enabled`): the
  `PrometheusRule` `<fullname>-redis`. Every alert must hold for 5 minutes.
  The pods are the current replicas of the `HorizontalPodAutoscaler` with
  `autoscaling.enabled`, otherwise `replicaCount`. The connections are the
  Redis client connections without the exporter's own one; each pod is
  expected to keep `redis.exporter.alerts.connectionsPerPod` (default `1`).

  | Alert | Severity | Condition |
  |---|---|---|
  | `RedisMemoryHigh` | warning | used memory above 80 % of `maxmemory` |
  | `RedisMemoryCritical` | critical | used memory above 90 % of `maxmemory` |
  | `RedisClientConnectionsMismatch` | warning | more than two pods, connections differ from pods × `connectionsPerPod` |
  | `RedisSingleClientConnection` | critical | more than three pods, connections at most `connectionsPerPod` |

  Without autoscaling, the connection alerts exist only when `replicaCount`
  is above two or three.

The application container gets the profile `redis` (`SPRING_PROFILES_INCLUDE`)
and `application-redis.yaml` in `/etc/spring`
(`SPRING_CONFIG_ADDITIONAL_LOCATION`), see
[Spring configuration files](#spring-configuration-files). Every change of
`application-redis.yaml` changes the `ExternalSecret` and therefore generates
new passwords and restarts Redis and the application (see below).

The ACL disables the `default` user and restricts the application user
(`redis.username`, default `<fullname>`) to keys below `redis.sessionNamespace`
with the commands in `redis.commands`. The ACL user cannot run `CONFIG`, so the
`indexed` Spring Session repository is not supported.

The passwords are generated once (`refreshPolicy: OnChange`). Changing the
`ExternalSecret` generates new ones (enabling or disabling the exporter
changes it, too); the Configuration Watcher restarts the application. Redis
reads `user.acl` (mounted by the operator with `subPath`) and
`redis-additional.conf` only at start, so the chart restarts it:

* The Redis resource carries the annotations `checksum/redis-secret` (the
  checksum of the `Password` generators and the `ExternalSecret`) and
  `checksum/redis-config` (`redis-additional.conf`). The operator copies them
  into the pod template, so a change restarts Redis. A new `maxmemory` does
  not renew the passwords.
* External Secrets may still be generating the new passwords when Redis
  restarts. The `ExternalSecret` writes the same checksum into the Secret
  (key `config-hash`). With `redis.storage.enabled`, an init container in the
  Redis pod waits until its Secret volume carries the checksum the pod was
  rendered for; the kubelet refreshes the volume at its next pod sync (up to
  about a minute). It uses the Redis image, no extra image. Without storage
  there is no such guard, because the operator mounts additional volumes only
  through `storage.volumeMount`.
* Argo CD applies the `Password` generators, the `ExternalSecret`, and the
  `ConfigMap` `<fullname>-redis-config` in sync wave `-1`, before the Redis
  resource.

The Redis resources carry no chart or application version labels: the
operator copies them into the pod template and Service selectors, and a label
change on the `ExternalSecret` would renew the password.

Run the rendering checks with `bash helm/tests/render-redis.sh`
from the repository root.

## Mail (SMTP)

Set `smtp.enabled: true` to configure the Spring Boot mail sender
(`spring.mail.*`). The chart creates the `ExternalSecret` `<fullname>-smtp`
from the store `secrets.store`. Its only key `application-smtp.yaml` is mounted
in `/etc/spring`. The application gets the
profile `smtp` in `SPRING_PROFILES_INCLUDE` and the directory in
`SPRING_CONFIG_ADDITIONAL_LOCATION`. The file sets:

* `spring.mail.host` and `spring.mail.port` from `smtp.host` and `smtp.port`.
* `spring.mail.username` and `spring.mail.password` from the Bitwarden secrets
  whose UUIDs are `smtp.username` and `smtp.password`.
* `mail.smtp.auth`, and for port `465` implicit TLS (`mail.smtp.ssl.enable`),
  for every other port mandatory STARTTLS (`mail.smtp.starttls.enable` and
  `mail.smtp.starttls.required`) in `spring.mail.properties`.
* `mail.from` in `spring.mail.properties` from `smtp.fromAddress`, if set.

The Secret carries the label `spring.cloud.kubernetes.secret`: with
`serviceAccount.configurationWatcher.enabled`, the Configuration Watcher
restarts the application after a change.

Run the rendering checks with `bash helm/tests/render-smtp.sh`
from the repository root.

## Single Sign-On (SSO)

Set `sso.enabled: true` to configure the sign-in with OpenID Connect
(`spring.security.oauth2.*`). The chart creates the `ExternalSecret`
`<fullname>-sso` from the store `secrets.store`. Its only key
`application-sso.yaml` is mounted in `/etc/spring`. The application gets the
profile `sso` in `SPRING_PROFILES_INCLUDE` and the directory in
`SPRING_CONFIG_ADDITIONAL_LOCATION`. The file sets:

* The client registration `sso` below `spring.security.oauth2.client`: client
  id and secret from the Bitwarden secrets whose UUIDs are `sso.clientId` and
  `sso.clientSecret`, `client-authentication-method` from
  `sso.clientAuthenticationMethod` (default `client_secret_post`; empty leaves
  it out, so Spring uses `client_secret_basic`), `authorization-grant-type` from
  `sso.authorizationGrantType`, `redirect-uri` from `sso.redirectUri` (default
  `{baseUrl}/login/oauth2/code/sso`), and `scope` from `sso.scopes`.
* The provider `sso`: `issuer-uri` from `sso.issuerUri` and
  `user-name-attribute` from `sso.userNameAttribute`.
* The JWT resource server: `spring.security.oauth2.resourceserver.jwt` with
  the `issuer-uri` from `sso.issuerUri` and the client id as the only
  `audiences` entry. There is no separate API audience.
* `kp.sso.roles-claim` from `sso.rolesAttribute` (path of the claim, segments
  separated by dots, for example `resource_access.<client>.roles`) and
  `kp.sso.groups-claim` from `sso.groupsAttribute`, and
  `kp.sso.role-group-parent` from `sso.roleGroupParent`: the parent group of
  the role groups without slashes (the applications read only the exact paths
  `/<parent>/<role>`; empty means top-level groups). The applications read
  these properties; an empty value leaves the property out.

A `sso.roleGroupParent` with a slash stops the rendering. A missing `sso.issuerUri`, `sso.clientId`, or `sso.clientSecret` stops
the rendering.

With `discord.auth.enabled`, both files could configure the JWT resource
server. `sso.jwtIDP` decides which one does: `sso` (default) writes it into
`application-sso.yaml`, `discord` into `application-discord-auth.yaml`. Issuer
and audience are those of the SSO in both cases, because Discord issues opaque
tokens. Any other value of `sso.jwtIDP` stops the rendering.

The Secret carries the label `spring.cloud.kubernetes.secret`: with
`serviceAccount.configurationWatcher.enabled`, the Configuration Watcher
restarts the application after a change.

Run the rendering checks with `bash helm/tests/render-sso.sh`
from the repository root.

## Field Encryption

Set `encryption.enabled: true` to configure the keys of the field encryption
(`torg.encryption.*`, AES-256-GCM). The chart creates the `ExternalSecret`
`<fullname>-encryption` from the store `secrets.store`. Its only key
`application-encryption.yaml` is mounted in `/etc/spring`. The application gets
the profile `encryption` in `SPRING_PROFILES_INCLUDE`. The file sets
`torg.encryption.current-key` from `encryption.currentKey` and
`torg.encryption.keys.<id>` for every entry of `encryption.keys`. Each key is
the Base64 of 32 random bytes. The ids stand in brackets (`"[<id>]"`), so that
Spring keeps them unchanged as map keys.

Every stored value carries the id of its key. **Never rename, change, or remove
a key while data is encrypted with it.** To rotate, add a key and switch
`encryption.currentKey`; the old keys stay.

Each entry of `encryption.keys` has an `id` (1 to 32 characters
`[A-Za-z0-9_-]`, unique) and a `vaultKey`: the UUID of the Bitwarden secret
with the key. Create the key by hand, for example with
`openssl rand -base64 32`; the chart never writes Bitwarden secrets.

A missing or unknown `encryption.currentKey`, an invalid or duplicate id, and a
key without `vaultKey` stop the rendering. Run the rendering checks with
`bash helm/tests/render-encryption.sh` from the repository root.

## Discord

Both parts are optional and independent. Each gets an `ExternalSecret` from the
store `secrets.store`, a Secret labelled for the Configuration Watcher, and a
Spring profile with its file in `/etc/spring`. The sensitive values are the
UUIDs of the Bitwarden secrets; a missing one stops the rendering.

* `discord.auth.enabled`: profile `discord-auth`, Secret
  `<fullname>-discord-auth`. `application-discord-auth.yaml` sets the OAuth2
  client registration and provider `discord` below
  `spring.security.oauth2.client`: client id and secret from Bitwarden
  (`discord.auth.clientId`, `discord.auth.clientSecret`),
  `client-authentication-method: client_secret_post`,
  `authorization-grant-type: authorization_code`, the scopes
  `discord.auth.scopes`, and the redirect URI `discord.auth.redirectUri`
  (default `{baseUrl}/login/oauth2/code/discord`). The provider uses the
  Discord endpoints below `https://discord.com` and the user name attribute
  `username`. Discord issues opaque access tokens without JWKS or token
  introspection, so the JWT resource server comes from the SSO: with
  `sso.enabled` and `sso.jwtIDP: discord`, the file also sets
  `spring.security.oauth2.resourceserver.jwt` with the `issuer-uri` from
  `sso.issuerUri` and the SSO client id (Bitwarden UUID `sso.clientId`, key
  `ssoClientId` of the Secret) as audience. With `sso.jwtIDP: sso`, the
  resource server is in `application-sso.yaml`, see
  [Single Sign-On (SSO)](#single-sign-on-sso).
* `discord.bot.enabled`: profile `discord-bot`, Secret
  `<fullname>-discord-bot`. `application-discord-bot.yaml` sets
  `discord.bot.enabled`, `application-id`, `public-key`, and `bot-token` from
  Bitwarden (`discord.bot.applicationId`, `discord.bot.publicKey`,
  `discord.bot.token`).

Run the rendering checks with `bash helm/tests/render-discord.sh`
from the repository root.

## Messaging (RabbitMQ)

Set `messaging.enabled: true` to connect the microservice to the shared
RabbitMQ broker (`rabbitmq` in namespace `messaging`). The chart only creates
resources of the RabbitMQ Messaging Topology Operator (`rabbitmq.com/v1beta1`)
in the application namespace:

* `User` `<messaging.user.name>` (default `<fullname>`). The operator generates
  its credentials into the Secret `<user>-user-credentials` (keys `username`
  and `password`).
* `Permission` with `configure: "^$"` and `write`/`read` restricted to
  `^<messaging.prefix>\..*` (default prefix `<fullname>`, regex-escaped;
  override with `messaging.permissions.write` / `.read`). The application
  declares nothing.
* `Exchange`, `Queue` and `Binding` for every entry of `messaging.exchanges`,
  `messaging.queues` and `messaging.bindings`. Names are `<fullname>-<name>`
  with dots replaced by dashes (bindings:
  `<fullname>-<source>-<destination>-<index>`), lowercase, at most 63 characters.
  Queue `type` (`quorum`, `classic`, `stream`) and `arguments` are passed
  through; most queue properties cannot be changed after creation.
* `Secret` `<fullname>-messaging`, generated by an `ExternalSecret` from the
  operator's Secret: `application-messaging.yaml` (host, port, virtual host,
  `dynamic: false`, user name, and password). It is labelled for the
  Configuration Watcher and refreshed every `messaging.refreshInterval`
  (default `secrets.defaultRefreshInterval`).
* External Secrets reads `<user>-user-credentials` through the secret reader,
  see [Secret reader](#secret-reader).

The application container gets the profile `messaging`
(`SPRING_PROFILES_INCLUDE`) and `application-messaging.yaml` at
`/etc/spring` (`SPRING_CONFIG_ADDITIONAL_LOCATION`), see
[Spring configuration files](#spring-configuration-files). It never mounts the
operator's Secret.

Central prerequisites, not created by the chart: the vhost (`messaging.vhost`,
required; rendering fails when empty), the onboarding of the namespace in the
annotation `rabbitmq.com/topology-allowed-namespaces` of the broker, and the
source exchanges of subscriptions (created by their publishers).

### Subscriptions

`messaging.subscriptions` lets the application consume the events of an
exchange, usually `<system>.events` of another application (routing keys
`<system>.<area>.<event>`). Each entry (`name`, `exchange`, `routingKeys` are
required) renders:

* `Queue` `<prefix>.<name>`: `delivery: group` (default) a quorum queue whose
  replicas compete; `delivery: broadcast` a stream queue (`x-max-age` from
  `maxAge`, default `1h`; segments of 10 MB) that every replica reads in full,
  over AMQP 0-9-1 without a plugin.
* One `Binding` per routing key from `exchange` to the queue.
* With `group` and `deadLetter` (default `true`): the queue `<prefix>.<name>.dlq`
  and the arguments `x-dead-letter-exchange: ""` and
  `x-dead-letter-routing-key: <prefix>.<name>.dlq` on the main queue. The
  default exchange needs no exchange resource and no permission of the
  application, because the broker dead-letters.
* The dead-letter queue has `x-delivery-limit` (`deadLetterDeliveryLimit`, default
  1000), because a quorum queue drops a message silently at the limit (20 by
  default); with `retry.park` it dead-letters through the retry exchange to the
  parking queue. The main queue dead-letters to the dead-letter queue, so its
  limit loses nothing.
* With `retry.enabled` (default `true`; `retry.delays`, default `5s`, `26s`,
  `2m15s`, `11m35s`, `1h`): the direct `Exchange` `<prefix>.<name>.retry` and
  one quorum `Queue` `<prefix>.<name>.retry.<n>` per delay, with
  `x-message-ttl` in milliseconds and dead-lettering back to
  `<prefix>.<name>`. The application publishes to the retry exchange with the
  routing key `<prefix>.<name>.retry.<n>`; publishing through the default
  exchange would need write permission on `amq.default`, that is on every queue.
* With `retry.park` (default `true`): the quorum `Queue` `<prefix>.<name>.parked`
  (no TTL, no dead-lettering), bound to the retry exchange with the routing key
  `<prefix>.<name>.parked`. The application parks a message there after the last
  retry and logs it as an error; somebody replays it by hand (shovel from
  `.parked` to the main queue in the management UI, see the user documentation).
* The permission stays on the prefix: the operator creates the bindings, so the
  application needs no read permission on the source exchange.
  `messaging.permissions.read` and `.write` still override it.
* In `application-messaging.yaml`, per subscription:
  `spring.cloud.stream.bindings.<name>-in-0.destination` (the exchange) and
  `.group` (the queue name `<prefix>.<name>`), the RabbitMQ binder consumer
  settings `declare-exchange: false`, `bind-queue: false`,
  `queue-name-group-only: true`, `auto-bind-dlq: false`, and for `broadcast`
  `prefetch` (default 100) and `requeue-rejected: false`; and
  `torg.events.subscriptions.<name>.exchange`, `.delivery`, `.queue`,
  `.routing-keys`, with `deadLetter` also `.dead-letter-queue` and
  `.retry.enabled`, `.retry.exchange`, `.retry.queue-prefix`, and
  `.retry.delays` (ISO 8601, for example `PT2M15S`), the binding `<n>-dlq-in-0`
  of the dead-letter queue (`destination` and `group` `<q>.dlq`, `max-attempts: 1`,
  `acknowledge-mode: MANUAL`, `prefetch: 1`, no declarations), and with `retry.park` also
  `.retry.parking-queue` and `.retry.parking-routing-key` (both `<prefix>.<name>.parked`).
* With `monitor.enabled`, the `PrometheusRule` `<fullname>-messaging`:
  `MessagingRetriedRepeatedly` (a retry queue above
  `messaging.alerts.retriesBeforeWarning` holds messages),
  `MessagingParkedMessages` (the parking queue is not empty for 5 minutes),
  `MessagingDeadLetterDropped` (`torg_events_dead_letter_dropped_total`; with
  parking only when parking fails), and
  `MessagingDeadLetterQueueNotEmpty`. The depth of
  `rabbitmq_detailed_queue_messages` per `queue` shows the dead letters per
  retry level.

```yaml
messaging:
  enabled: true
  vhost: torganized-play
  prefix: torg-codex
  exchanges:
    - name: torg-codex.events
  subscriptions:
    - name: dcis-events            # consumer of the events of DCIS
      exchange: dcis.events
      routingKeys: [dcis.mission.*, dcis.user-profile.#]
    - name: cluster-events         # cluster events between the replicas
      exchange: torg-codex.events
      delivery: broadcast
      maxAge: 10m
      routingKeys: [torg-codex.cluster.#]
```

Rendering fails for a missing or invalid `name`, `exchange`, or `routingKeys`,
an unknown `delivery`, a duplicate `name`, `deadLetter`, `retry`, `maxAge`, or `prefetch`
on the wrong `delivery`, an invalid delay, and a clash with `queues` or
`exchanges`. The full description is in
`docs/modules/ROOT/pages/configuration/messaging.adoc`. Sources: Spring Cloud
Stream RabbitMQ binder (consumer properties `bindQueue`, `declareExchange`,
`queueNameGroupOnly`, `autoBindDlq`, `containerType`; stream support),
RabbitMQ access control, quorum queues, streams, and the Prometheus metrics.

The Secret is owned by the operator and carries no Configuration Watcher label:
after a credentials rotation the application must be restarted by hand.

Topology resources carry no chart or application version labels.

Run the rendering checks with `bash helm/tests/render-messaging.sh` and
`bash helm/tests/render-messaging-subscriptions.sh` from the repository root.

BREAKING (4.0.0): the RabbitMQ user and permission of the application move into
the chart. Remove a centrally created `User`/`Permission` of the same name
before upgrading.

## Init containers and data images

`initContainers` lists complete container specs. The chart renders them as a
template, so `"{{ .Values.image.tag }}"` works, and copies them into the
Deployment in the given order. They can mount the volume `tmp` and the volumes
of `dataImages` and `mounts` by name.

`dataImages` mounts OCI images read-only as Kubernetes image volumes
(Kubernetes 1.36 or newer, containerd 2.1 or newer). A data image holds files
only, for example the Liquibase changelogs and data of a system:

| Key | Meaning |
|---|---|
| `name` | volume name, unique among the volumes of the pod |
| `repository` | image repository |
| `tag` | image tag; required unless `digest` is set |
| `digest` | image digest (`sha256:...`); takes precedence over `tag` |
| `pullPolicy` | `IfNotPresent` (default), `Always`, or `Never` |
| `mountPath` | where the containers see the content |
| `subPath` | directory inside the image to mount (optional) |
| `deployment` | mount into the application container (default `true`) |
| `dbUpdate` | mount into the db-update job (default `false`) |

Example: the db-update job reads the schema image at `/schema` and the data
image at `/data`; the application reads only the data image.

```yaml
dataImages:
  - name: schema
    repository: quay.io/paladinsinn/codex-data-schema
    tag: 1.5.0
    mountPath: /schema
    subPath: schema
    deployment: false
    dbUpdate: true
  - name: data
    repository: quay.io/paladinsinn/codex-data-open
    tag: 1.5.0
    mountPath: /data
    subPath: data
    dbUpdate: true
```

A missing image keeps the pod in `ContainerCreating` (`ErrImagePull`), so a
wrong tag never starts the application without its data.

The db-updater image starts with `java -jar /app.jar`, which ignores other
classpath entries. To read the changelogs from the data images, replace its
entrypoint with `dbUpdate.command` and `dbUpdate.args`:

```yaml
dbUpdate:
  command: [java, -XX:MaxRAMPercentage=75.0, "-Dloader.path=/schema,/data",
            -cp, /app.jar, org.springframework.boot.loader.launch.PropertiesLauncher]
  args: [--update-database]
```

## Database update

With `dbUpdate.enabled`, a job applies the Liquibase changelogs before each
rollout. With `postgres.enabled`, it is a `Sync` hook of Argo CD: the cluster
(wave 0), the extensions (`postgres.extensionsSyncWave`, default 1), the job
(`dbUpdate.syncWave`, default 2), and then the `Deployment`, the
`HorizontalPodAutoscaler`, the `Ingress`, and the `ExternalSecrets`
`<fullname>-jdbc` and `<fullname>-messaging` (one wave later). For any other
database, it is a `PreSync` hook. With Helm, it is a `post-install` hook with
`postgres.enabled`, otherwise a `pre-install` hook, and always a `pre-upgrade`
hook.

The init container `wait-for-database` (`dbUpdate.waitForDatabase`, PostgreSQL
only) waits up to `timeoutSeconds` (default 300) until the primary accepts a
read-write connection of the application account and the extensions exist.
`dbUpdate.activeDeadlineSeconds` (default 900) must be higher than
`(backoffLimit + 1) * timeoutSeconds`. It uses the TLS settings of the
db-updater: the JDBC URL, then `dbUpdate.database.sslMode` (recommended:
`verify-full`) and `dbUpdate.database.caSecretName` (`<cluster>-ca`).

`docs/modules/ROOT/pages/configuration/database-update.adoc` describes the
first installation with plain Helm, the health check of Argo CD for the kind
`Database`, and the troubleshooting. Run the checks with
`bash helm/tests/render-db-update.sh`.

## Argo CD Image Updater

With `imageUpdater.enabled`, the chart creates an `ImageUpdater` resource for
the [Argo CD Image Updater](https://argocd-image-updater.readthedocs.io/en/stable/).
The updater then follows new tags of the application image and commits them
into a values file of the GitOps repository. The cluster setup is described in
the cluster-gitops manual (page "Argo CD Image Updater") and in MADR-004.

Requirements:

* The updater and its CRD `imageupdaters.argocd-image-updater.argoproj.io` run
  in the cluster. Without the CRD, the sync of the Application fails.
* The `ImageUpdater` lives in the namespace of the Argo CD Applications
  (`imageUpdater.namespace`, default `argocd`), not in the namespace of the
  release. The `AppProject` of the Application must allow that namespace as
  destination.
* Exactly one `ImageUpdater` matches an Application. Remove a hand-made
  resource first and wait until it is gone: if another Argo CD Application owns
  a resource of the same name (`<fullname>`), the sync fails with
  `FailOnSharedResource=true`; a resource of another name makes two
  `ImageUpdater`s overwrite each other's changes.

| Key | Meaning |
|---|---|
| `namespace` | namespace of the Argo CD Applications (default `argocd`) |
| `application` | exact name of the Argo CD Application; defaults to the release name, which Argo CD sets to the Application name; glob characters (`*`, `?`, `[`, `]`) are rejected, so the updater cannot change other Applications |
| `alias` | alias of the image in the `ImageUpdater` (default `app`) |
| `imageName` | image to follow; defaults to `image.repository` |
| `updateStrategy` | `newest-build` (default), `semver`, `digest`, `alphabetical`, or `calver` |
| `allowTags` | `regexp:<expression>` or `any`; the default allows only tags that end with a commit hash |
| `ignoreTags` | glob patterns of tags to leave out |
| `pullSecret` | registry credentials for this image, e.g. `pullsecret:argocd/quay-io`; empty uses the registry configuration of the updater |
| `writeBack.method` | `git:secret:<secret>` (default `git:secret:image-updater-git`) or `argocd` |
| `writeBack.repository` | GitOps repository of the values file; required for the Git write-back |
| `writeBack.branch` | branch to commit to (default `main`) |
| `writeBack.valuesFile` | path of the values file from the repository root, with a leading `/`; required for the Git write-back |

The updater writes `image.repository` and `image.tag` into
`writeBack.valuesFile`. Add that file as the **last** values file of the
Application, so its keys win. `dbUpdate.image` and `dataImages` do not follow
the updater.

The default `allowTags` fits pipelines that push every build with a tag that
ends with the commit hash (`1.5.0-f158282`, `1.5.1-SNAPSHOT-044e3e9`) next to
moving tags (`latest`, `1.5.1-SNAPSHOT`). The updater treats tags as immutable,
so it must not see moving tags. For an instance that runs only releases, use
`semver` with the release tags:

```yaml
imageUpdater:
  enabled: true
  updateStrategy: semver
  allowTags: 'regexp:^[0-9]+\.[0-9]+\.[0-9]+$'
  writeBack:
    repository: https://github.com/KaiserpfalzEDV/gitops-paladins-inn.git
    valuesFile: /pandur/torganized-play/config/torg-codex-ng.image.yml
```

Example for a development instance that follows snapshots and releases:

```yaml
imageUpdater:
  enabled: true
  writeBack:
    repository: https://github.com/KaiserpfalzEDV/gitops-paladins-inn.git
    valuesFile: /pandur/torganized-play/config/torg-codex-ng-dev.image.yml
```

## Changelog

### Version 4.0.0

All mounted Spring configuration files are files in `/etc/spring` (one
projected volume), see
[Spring configuration files](#spring-configuration-files). `applicationConfig`
moves from `/deployments` to `/etc/spring`. Redis and messaging
ship `application-redis.yaml` and `application-messaging.yaml` in Secrets of
External Secrets instead of ConfigMaps with config tree imports;
`redis.mountPath` and `messaging.mountPath` are gone.

`postgres.injectEnvironment` no longer injects `SPRING_DATASOURCE_URL`,
`SPRING_DATASOURCE_USERNAME`, and `SPRING_DATASOURCE_PASSWORD`: it enables the
profile `jdbc` with `application-jdbc.yaml`, see [PostgreSQL](#postgresql).
`postgres.lazyConnections` adds lazy connections and the read-only pool.
Messaging and JDBC share the [Secret reader](#secret-reader).

The ServiceAccount of the application is named `<fullname>-app` by default
(`serviceAccount.name` still overrides it).

Optional Spring Boot mail configuration, see [Mail (SMTP)](#mail-smtp).

Optional field encryption keys, see [Field Encryption](#field-encryption).

The SSO ships `application-sso.yaml` in the Secret `<fullname>-sso` (profile
`sso`) with the complete OpenID Connect configuration, the properties
`kp.sso.roles-claim`, `kp.sso.groups-claim`, and `kp.sso.role-group-parent`,
and `sso.jwtIDP`, see
[Single Sign-On (SSO)](#single-sign-on-sso).

Every `option.<name>.yaml` has its definitions in `templates/_<name>.tpl`;
`templates/_helpers.tpl` keeps the shared ones.

The profile `k8s` is always active with `application-k8s.yaml` from the
`ConfigMap` `<fullname>-k8s`, see
[Spring configuration files](#spring-configuration-files). It replaces the
environment variables `MANAGEMENT_SERVER_PORT` and
`MANAGEMENT_ENDPOINT_SHUTDOWN_ACCESS`.

Optional Discord sign-in and bot, see [Discord](#discord).

Optional `ImageUpdater` resource for the Argo CD Image Updater
(`imageUpdater`), see [Argo CD Image Updater](#argo-cd-image-updater).

Init containers (`initContainers`), data images (`dataImages`), and
`dbUpdate.command`/`dbUpdate.args`, see
[Init containers and data images](#init-containers-and-data-images).

Optional RabbitMQ messaging, see [Messaging (RabbitMQ)](#messaging-rabbitmq).

PostgreSQL gets the `NetworkPolicy` `<fullname>-postgres` and, with
`postgres.cluster.monitoring.enabled`, the CloudNativePG `PodMonitor` and the
`PrometheusRule` `<fullname>-postgres`. See [PostgreSQL](#postgresql).

The Redis session store gets the `NetworkPolicy` `<fullname>-redis` (only the
application pods of the release reach Redis) and Redis metrics: the exporter
sidecar with its own ACL user, and a `PodMonitor` with `monitor.enabled`. See
[Redis session store](#redis-session-store).

Breaking: `sso.secretKey`, the Secret `<fullname>-sso-config`, and the
environment variables `SSO_*` (`envFrom` with the prefix `SSO_`) are gone.
`sso.clientId` and `sso.clientSecret` are now UUIDs of Bitwarden secrets.
Applications read the settings from `application-sso.yaml` instead of
`${SSO_*}` placeholders.

Breaking: the RabbitMQ user and permission of the application move into the
chart; remove a centrally created `User`/`Permission` of the same name before
upgrading.

Breaking: with `postgres.enabled`, the db-update job is a `Sync` hook of Argo CD
that runs after the cluster and before the application, see
[Database update](#database-update).

Breaking: the `NetworkPolicy` `<fullname>-postgres` admits only the
application, the db-update job, the operator, and Prometheus. Add every other
client of the database to `cnpg.networkPolicy.extraClients` before upgrading.

Optional Redis session store, see [Redis session store](#redis-session-store).

The NetworkPolicy of the Configuration Watcher is documented as it behaves: the
management port is open for public health checks, not limited to the watcher.

Optional one-time database update job (`dbUpdate`) for the rollout of an
application.

Upgrading an existing Redis renews its passwords; Redis restarts by itself and
waits for the new Secret (with `redis.storage.enabled`).

Every `ExternalSecret` except `<fullname>-redis` renders the defaults of
External Secrets: `target.deletionPolicy`, `target.template.mergePolicy`, and
the `conversionStrategy`, `decodingStrategy`, and `metadataPolicy` of each
`remoteRef`. Argo CD no longer reports `<fullname>-jdbc` and
`<fullname>-messaging` as `OutOfSync`. The text of `<fullname>-redis` feeds
its `config-hash`, so it stays unchanged to keep the Redis passwords.

### Version 3.0.0-alpha.6

Set `postgres.injectEnvironment: false` to keep the PostgreSQL cluster enabled
without injecting `SPRING_DATASOURCE_URL`, `SPRING_DATASOURCE_USERNAME`, or
`SPRING_DATASOURCE_PASSWORD` into the application container. The default is
`true`, preserving existing deployments. Mount the `<cluster>-app` Secret
using `mounts` when the application reads credentials from files.

Each `externalSecrets` entry can provide `targetLabels` and
`targetAnnotations`. These are applied to the generated Kubernetes Secret
through `spec.target.template.metadata`, for example to opt into Spring Cloud
Kubernetes Configuration Watcher notifications.

Mounted volume specifications render at the correct indentation. Application
pods include the component label used by the Service selector.

Set `serviceAccount.configurationWatcher.enabled: true` to deploy a separate
Spring Cloud Kubernetes Configuration Watcher, its service account, namespace
Role and RoleBinding, and a NetworkPolicy for the application's ports. Keep
`serviceAccount.automount: false` for the application. The watcher
mounts its own token and sends HTTP shutdown requests after labelled Secret
updates, allowing Kubernetes to restart the application with fresh mounted data.
Only this switch enables `MANAGEMENT_ENDPOINT_SHUTDOWN_ACCESS=unrestricted`
in the application container; applications should keep shutdown disabled otherwise.
This requires `service.enabled: true` and `metrics.enabled: true`, plus an
application with a shutdown endpoint on the management port.

The NetworkPolicy `<fullname>-management` keeps the application port and the
management port open to all sources: the management port serves the public
health checks. The ingress routes `/actuator/health` to it, with
`metrics.exposeMetrics: true` also `/actuator/prometheus` and
`/actuator/metrics`; kubelet probes and Prometheus reach it directly.
`/actuator/shutdown` is not routed through the ingress, but the shutdown
endpoint the watcher calls is on the same port, so every client in the cluster
that can reach the pod can stop the application; Kubernetes restarts it, with a
brief outage for a single replica.

The default controller image is a digest-pinned upstream 3.3.0 release
(amd64). `serviceAccount.configurationWatcher.image`, `nodeSelector` and
`refreshDelay` can be overridden; the default delay is 120000 milliseconds.
No Secret values belong in these settings.

Run the configuration rendering regression checks with
`bash helm/tests/render-configuration.sh` from the repository root.

### Version 2.3.0
- Added support for HashiCorp Vault via External Secrets Operator.

### Version 2.1.6

- Reconfigured the default probes. Startup probes now runs every second for 300 Seconds.

### Version 2.1.3

- Corrected the postgresql connection name.

### Version 2.1.0

- Added env and envFrom to the microservice values file.
