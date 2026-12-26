# Changelog

## [4.0.0](https://github.com/KaiserpfalzEDV/helm-microservice/compare/v4.0.0-alpha.9...v4.0.0) (2026-12-26)


### ⚠ BREAKING CHANGES

* the RabbitMQ user and permission of an application move into the chart. Remove a centrally created `User`/`Permission` of the same name before upgrading.
* the NetworkPolicy `{fullname}-postgres` admits only the application, the db-update job, the operator, the cluster's pods, and Prometheus. Add every other database client to `cnpg.networkPolicy.extraClients` before upgrading.
* `applicationConfig` moves from `/deployments` to `/etc/spring`; `redis.mountPath` and `messaging.mountPath` are gone. `postgres.injectEnvironment` enables the profile `jdbc` instead of the variables `SPRING_DATASOURCE_URL`, `SPRING_DATASOURCE_USERNAME`, and `SPRING_DATASOURCE_PASSWORD`. `application-k8s.yaml` replaces `MANAGEMENT_SERVER_PORT` and `MANAGEMENT_ENDPOINT_SHUTDOWN_ACCESS`. The ServiceAccount of the application is named `{fullname}-app` by default.
* `sso.secretKey`, the Secret `{fullname}-sso-config`, and the `SSO_*` environment variables are gone; `sso.clientId` and `sso.clientSecret` are UUIDs of Bitwarden secrets.
* Without metrics.enabled, the Actuator moves from the application port to port 8081. Clients that called /actuator/* on the application port must use the management port.

### Features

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

* describe the open management port of the NetworkPolicy of the Configuration Watcher ([49fbd0b](https://github.com/KaiserpfalzEDV/helm-microservice/commit/49fbd0b650e6d34774eac085bedd68238d9eb2c4))
* explicit relabel action in the Redis `PodMonitor`, so Argo CD shows no difference ([49fbd0b](https://github.com/KaiserpfalzEDV/helm-microservice/commit/49fbd0b650e6d34774eac085bedd68238d9eb2c4))
* **helm:** render the defaults of the ExternalSecrets so Argo CD reports them as synced ([0ad0fc6](https://github.com/KaiserpfalzEDV/helm-microservice/commit/0ad0fc68cc8e607b3e3dc983b7f6654f93163da2))
* restricted security context for the Redis container ([49fbd0b](https://github.com/KaiserpfalzEDV/helm-microservice/commit/49fbd0b650e6d34774eac085bedd68238d9eb2c4))
* the `ImageUpdater` matches only the Application of the release ([49fbd0b](https://github.com/KaiserpfalzEDV/helm-microservice/commit/49fbd0b650e6d34774eac085bedd68238d9eb2c4))
