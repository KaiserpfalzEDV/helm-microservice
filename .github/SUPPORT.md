<!--
Copyright (c) 2026 Roland T. Lichti
SPDX-License-Identifier: Apache-2.0
-->
# Getting Help

The issue tracker of this repository is the support channel for the Helm chart `microservice` of Kaiserpfalz
EDV-Service. Use it to report bugs, ask questions, and suggest new features.

## Before You Open an Issue

1. Read the user documentation in [`docs/modules/ROOT`](../docs/modules/ROOT/pages).
2. Search the [open and closed issues](https://github.com/KaiserpfalzEDV/helm-microservice/issues?q=is%3Aissue).
   Your problem may already be known.
3. Open one issue for each problem or idea.
4. Choose the form that fits: **Something is broken**, **I have an idea**, or **I have a question**.

## Reporting a Bug

Tell us:

* which part of the chart is affected;
* the chart version;
* the smallest values file that shows the problem;
* what you expected to happen;
* what happened instead, with the exact error message of Helm, Argo CD, or the operator.

## Suggesting a Feature

Describe the problem you want to solve, not only the solution. Tell us who would use the feature and how often.

## Asking a Question

Questions about using the chart are welcome. Questions about the operators that the chart uses (CloudNativePG,
External Secrets, redis-operator, RabbitMQ Messaging Topology Operator) belong to their projects.

## Please Do Not Post

* **Secret values.** This includes passwords, tokens, keys of the field encryption, and rendered Secrets. If you
  posted one by mistake, revoke it at once.
* **Security vulnerabilities.** Report them privately as described in the
  [security policy](https://github.com/KaiserpfalzEDV/helm-microservice/security/policy), not in a public issue.

## Languages

Write in English or German.

## What Happens Next

We read every issue and add labels for the kind of issue. We may ask you for more details. An issue is closed when
the fix or feature is released, or when it is not planned; we always give a reason.
