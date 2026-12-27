# CloudNativePG default alerts

The `*.yaml` files in this directory are unchanged copies of `charts/cluster/prometheus_rules/*.yaml` from the
CloudNativePG `cluster` Helm chart, version 0.9.0 (<https://github.com/cloudnative-pg/charts>). They are licensed under
the Apache License, Version 2.0; see [LICENSE](LICENSE).

The microservice chart renders them in its own `PrometheusRule` "<fullname>-postgres" with the same parameters as the
`cluster` chart. A Helm chart cannot compute the values of its subchart, so this is the only way to leave out
`CNPGClusterHACritical` and `CNPGClusterHAWarning` only for a single-instance cluster.

The chart never renders the copies of `CNPGClusterHACritical` and `CNPGClusterHAWarning`. Their expression selects only
the namespace, so each cluster's rule also fires for every other cluster of the namespace, for example a
single-instance cluster. The chart renders both alerts in its own group with the same expression and the pod selector
of the cluster. The rendering test checks that they equal the copies apart from the selector. Drop them when the
`cluster` chart selects the pods of the cluster.

When the `cluster` dependency in `Chart.yaml` is upgraded, copy the files of the new version into this directory. The
rendering test `tests/render-postgres.sh` fails while they differ from the dependency's own rules.
