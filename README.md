<!--
Copyright (c) 2026 Roland T. Lichti
SPDX-License-Identifier: Apache-2.0
-->
# Microservice Helm Chart

The Helm chart `microservice` deploys a Spring Boot microservice on Kubernetes. It adds the services that the
application needs as options: a PostgreSQL cluster of CloudNativePG, a Redis session store, RabbitMQ messaging,
mail, single sign-on, the keys of the field encryption, Discord, data images, and the Argo CD Image Updater. Every
option writes its settings as a Spring configuration file into `/etc/spring`. Secrets come from Bitwarden through
the External Secrets Operator; the chart only reads them.

## Installation

```shell
helm install <release> oci://quay.io/kaiserpfalzedv/helm/microservice --version <version>
```

In an Argo CD Application, set `repoURL: quay.io/kaiserpfalzedv/helm`, `chart: microservice`, and
`targetRevision: <version>`.

## Documentation

* User documentation: [`docs/modules/ROOT`](docs/modules/ROOT/pages/index.adoc), one page per option.
* Architecture (arc42, ADRs, concepts): [`docs/modules/arc42`](docs/modules/arc42/pages/index.adoc).
* Values: [`helm/values.yaml`](helm/values.yaml), every value with a comment.
* Changes: [`helm/CHANGELOG.md`](helm/CHANGELOG.md), written by release-please.

## Development

1. Run `helm dependency build helm`.
2. Change the chart below `helm/` and its rendering check `helm/tests/render-<option>.sh`.
3. Run `helm lint helm` and every check in `helm/tests/`.
4. Commit with a Conventional Commit message and sign-off (`git commit -s`).

The rules for people and AI agents are in [`docs/CLAUDE.md`](docs/CLAUDE.md). See
[`CONTRIBUTING.md`](CONTRIBUTING.md) for the contribution process and [`.github/SUPPORT.md`](.github/SUPPORT.md) for
help.

## License

Copyright (c) 2026 Roland T. Lichti, Kaiserpfalz EDV-Service. Licensed under the [Apache License 2.0](LICENSE).
Contributions need the sign-off of the Individual Contributor License Agreement; companies also sign the
[KES Corporate Contributor License Agreement](KES%20Corporate%20Contributor%20License%20Agreement%20(2019-12-31).pdf).
