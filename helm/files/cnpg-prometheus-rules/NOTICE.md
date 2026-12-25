# CloudNativePG default alerts

The `*.yaml` files in this directory are unchanged copies of `charts/cluster/prometheus_rules/*.yaml` from the
CloudNativePG `cluster` Helm chart, version 0.9.0 (<https://github.com/cloudnative-pg/charts>). They are licensed under
the Apache License, Version 2.0; see [LICENSE](LICENSE).

The microservice chart renders them in its own `PrometheusRule` "<fullname>-postgres" with the same parameters as the
`cluster` chart. A Helm chart cannot compute the values of its subchart, so this is the only way to leave out
`CNPGClusterHACritical` and `CNPGClusterHAWarning` only for a single-instance cluster.

When the `cluster` dependency in `Chart.yaml` is upgraded, copy the files of the new version into this directory. The
rendering test `tests/render-postgres.sh` fails while they differ from the dependency's own rules.
