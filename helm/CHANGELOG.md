# Changelog

## [4.0.0](https://github.com/KaiserpfalzEDV/helm-microservice/compare/v4.0.0-alpha.11...v4.0.0) (2026-12-28)


### ⚠ BREAKING CHANGES

* **db-update:** with postgres.enabled, the default of dbUpdate.hook is Sync, and the default of dbUpdate.database.secretName is <cluster>-app. A database that is not PostgreSQL needs dbUpdate.waitForDatabase.enabled: false.
* **helm:** a new cluster no longer grants superuser rights to app and has no Secret <cluster>-superuser. An existing cluster keeps the right of app until ALTER ROLE app NOSUPERUSER, but the operator deletes a generated Secret <cluster>-superuser as soon as enableSuperuserAccess is false. Move statements that need superuser rights to postgres.extensions.
* the RabbitMQ user and permission of an application move into the chart. Remove a centrally created `User`/`Permission` of the same name before upgrading.
* the NetworkPolicy `{fullname}-postgres` admits only the application, the db-update job, the operator, the cluster's pods, and Prometheus. Add every other database client to `cnpg.networkPolicy.extraClients` before upgrading.
* `applicationConfig` moves from `/deployments` to `/etc/spring`; `redis.mountPath` and `messaging.mountPath` are gone. `postgres.injectEnvironment` enables the profile `jdbc` instead of the variables `SPRING_DATASOURCE_URL`, `SPRING_DATASOURCE_USERNAME`, and `SPRING_DATASOURCE_PASSWORD`. `application-k8s.yaml` replaces `MANAGEMENT_SERVER_PORT` and `MANAGEMENT_ENDPOINT_SHUTDOWN_ACCESS`. The ServiceAccount of the application is named `{fullname}-app` by default.
* `sso.secretKey`, the Secret `{fullname}-sso-config`, and the `SSO_*` environment variables are gone; `sso.clientId` and `sso.clientSecret` are UUIDs of Bitwarden secrets.
* Without metrics.enabled, the Actuator moves from the application port to port 8081. Clients that called /actuator/* on the application port must use the management port.

### Features

* **db-update:** run the db-update job after the cluster and before the application ([fa03bc0](https://github.com/KaiserpfalzEDV/helm-microservice/commit/fa03bc0b6190e6f2595416d339dfe8f8855ad82e))
* **helm:** add messaging subscriptions with dead letter retry and alerts ([b2882e7](https://github.com/KaiserpfalzEDV/helm-microservice/commit/b2882e70266cfdec66d5399082651eb1be711dcd))
* **helm:** configure the dead-letter consumer and protect the dead-letter queue from the delivery limit ([04822bd](https://github.com/KaiserpfalzEDV/helm-microservice/commit/04822bdd42c45fb34d10486b008e6b832633616f))
* **helm:** park messages after the last retry of a group subscription ([4aec13a](https://github.com/KaiserpfalzEDV/helm-microservice/commit/4aec13a6a53450c93739abbc0e626bf82578250f))
* **helm:** run the application account without superuser rights and create extensions through the operator ([75950c5](https://github.com/KaiserpfalzEDV/helm-microservice/commit/75950c5599a9a4ae5f8a15f0a011e468ee98867a))
* init containers, data images, and `dbUpdate.command`/`dbUpdate.args` ([49fbd0b](https://github.com/KaiserpfalzEDV/helm-microservice/commit/49fbd0b650e6d34774eac085bedd68238d9eb2c4))
* NetworkPolicy, metrics, alerts, and restarts for the Redis session store ([49fbd0b](https://github.com/KaiserpfalzEDV/helm-microservice/commit/49fbd0b650e6d34774eac085bedd68238d9eb2c4))
* NetworkPolicy, monitoring, and alerts for PostgreSQL ([49fbd0b](https://github.com/KaiserpfalzEDV/helm-microservice/commit/49fbd0b650e6d34774eac085bedd68238d9eb2c4))
* optional `ImageUpdater` resource for the Argo CD Image Updater ([49fbd0b](https://github.com/KaiserpfalzEDV/helm-microservice/commit/49fbd0b650e6d34774eac085bedd68238d9eb2c4))
* optional keys of the field encryption from Bitwarden (profile `encryption`) ([49fbd0b](https://github.com/KaiserpfalzEDV/helm-microservice/commit/49fbd0b650e6d34774eac085bedd68238d9eb2c4))
* optional one-time database update job for the rollout of an application ([49fbd0b](https://github.com/KaiserpfalzEDV/helm-microservice/commit/49fbd0b650e6d34774eac085bedd68238d9eb2c4))
* optional RabbitMQ messaging with the topology of the Messaging Topology Operator ([49fbd0b](https://github.com/KaiserpfalzEDV/helm-microservice/commit/49fbd0b650e6d34774eac085bedd68238d9eb2c4))
* optional Redis session store ([49fbd0b](https://github.com/KaiserpfalzEDV/helm-microservice/commit/49fbd0b650e6d34774eac085bedd68238d9eb2c4))
* publish the microservice Helm chart from its own repository ([71a029a](https://github.com/KaiserpfalzEDV/helm-microservice/commit/71a029adca164bb6c63f4ead2e71ee1bab52c711))
* run the Spring Boot Actuator only on the management port ([a7a77dc](https://github.com/KaiserpfalzEDV/helm-microservice/commit/a7a77dca33fee53fc669086ad6366793e6a18f9a))
* set the client authentication method and the role group parent of the SSO ([49fbd0b](https://github.com/KaiserpfalzEDV/helm-microservice/commit/49fbd0b650e6d34774eac085bedd68238d9eb2c4))
* ship `application-sso.yaml` for the SSO in the Secret `{fullname}-sso` (profile `sso`) ([49fbd0b](https://github.com/KaiserpfalzEDV/helm-microservice/commit/49fbd0b650e6d34774eac085bedd68238d9eb2c4))
* Spring Boot configuration files in `/etc/spring` for the profiles `k8s`, `jdbc`, `redis`, `messaging`, `smtp`, `discord-auth`, and `discord-bot` ([49fbd0b](https://github.com/KaiserpfalzEDV/helm-microservice/commit/49fbd0b650e6d34774eac085bedd68238d9eb2c4))


### Bugfixes

* **db-update:** never connect with less protection than the db-updater while waiting ([94b8f8b](https://github.com/KaiserpfalzEDV/helm-microservice/commit/94b8f8b9216ee49358993c9b3f27b1fa56a77283))
* describe the open management port of the NetworkPolicy of the Configuration Watcher ([49fbd0b](https://github.com/KaiserpfalzEDV/helm-microservice/commit/49fbd0b650e6d34774eac085bedd68238d9eb2c4))
* explicit relabel action in the Redis `PodMonitor`, so Argo CD shows no difference ([49fbd0b](https://github.com/KaiserpfalzEDV/helm-microservice/commit/49fbd0b650e6d34774eac085bedd68238d9eb2c4))
* **helm:** consume broadcast subscriptions over AMQP and keep the read permission on the prefix ([9173c03](https://github.com/KaiserpfalzEDV/helm-microservice/commit/9173c03d73d5d93464fc8c944cc0cd22559516b2))
* **helm:** keep the schemas of the extensions away from the application account ([c9e0fd3](https://github.com/KaiserpfalzEDV/helm-microservice/commit/c9e0fd31f8dd28ca77cd957b5e8ab581bb62f2bf))
* **helm:** render the defaults of the ExternalSecrets so Argo CD reports them as synced ([0ad0fc6](https://github.com/KaiserpfalzEDV/helm-microservice/commit/0ad0fc68cc8e607b3e3dc983b7f6654f93163da2))
* **postgres:** select the pods of the cluster in the CloudNativePG HA alerts ([ebfaeed](https://github.com/KaiserpfalzEDV/helm-microservice/commit/ebfaeed3f3cbe468838e1ad729e517a232cec26a))
* restricted security context for the Redis container ([49fbd0b](https://github.com/KaiserpfalzEDV/helm-microservice/commit/49fbd0b650e6d34774eac085bedd68238d9eb2c4))
* **test:** read variables instead of pipes in the Redis rendering check ([d3b825a](https://github.com/KaiserpfalzEDV/helm-microservice/commit/d3b825aef97ee433a8bf5552dc7907f8e8a3a0e6))
* the `ImageUpdater` matches only the Application of the release ([49fbd0b](https://github.com/KaiserpfalzEDV/helm-microservice/commit/49fbd0b650e6d34774eac085bedd68238d9eb2c4))
