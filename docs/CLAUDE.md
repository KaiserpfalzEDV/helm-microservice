<!--
Copyright (c) 2026 Roland T. Lichti
SPDX-License-Identifier: Apache-2.0
-->
# Microservice Helm Chart Constitution

> **AI Agent Instruction:** This document is the single source of truth for the architectural governance of the Helm
> chart `microservice`. Every plan, task, and change MUST comply with all `MUST` and `MUST NOT` rules below. The root
> `CLAUDE.md` only imports this file.

---

## 1. Repository Layout

The repository holds one Helm chart and its documentation. The chart deploys a Spring Boot microservice and the
services it needs as options (ADR-002).

| Path | Content |
| :--- | :--- |
| `helm/Chart.yaml` | Name, version (release-please, ADR-006), and the dependency `cluster` of CloudNativePG (alias `postgres`). |
| `helm/values.yaml` | Documented defaults of all options. Every value MUST have a comment. |
| `helm/templates/option.<name>.yaml` | Resources of one option, guarded by `<name>.enabled` (ADR-002). |
| `helm/templates/_<name>.tpl` | Named templates of one option, prefix `microservice.<name>.` (ADR-002). |
| `helm/templates/_helpers.tpl` | Shared named templates only: names, labels, Spring profiles, the Bitwarden profile Secret frame, the secret store reference, the secret reader, and the data images. |
| `helm/templates/deployment.yaml`, `service.yaml`, `ingress.yaml`, ... | The application itself. |
| `helm/files/` | Files that templates embed, such as Prometheus rules. |
| `helm/tests/render-<name>.sh` | Rendering checks of one option (ADR-005). |
| `helm/README.md` | Short reference of the chart, shipped inside the chart package. |
| `docs/` | Antora component `helm-microservice`: user documentation (`modules/ROOT`) and architecture (`modules/arc42`). |
| `.github/workflows/` | `helm-chart.yml` (lint and checks), `release-please.yml` (releases and publication to Quay). |

---

## 2. Core Architectural Principles

### I. One Option, Two Files

- **Layout:** Each option MUST live in `templates/option.<name>.yaml` and, if it has named templates, in
  `templates/_<name>.tpl` (ADR-002). Shared definitions MUST stay in `templates/_helpers.tpl` and MUST NOT be copied.
- **Default off:** Every option MUST be off by default (`enabled: false`), except the always-on profile `k8s`.
- **Refactoring:** A change that only moves definitions MUST NOT change the rendered output. Prove it by comparing
  the output of all rendering checks before and after the change.

### II. Spring Configuration Files

- **One file per option:** An option that configures the application MUST write one complete
  `application-<profile>.yaml` (ADR-003). Files with credentials live in a Secret.
- **One location:** All files MUST be mounted into the projected volume `/etc/spring`. The deployment sets
  `SPRING_CONFIG_ADDITIONAL_LOCATION=file:/etc/spring/` and the profiles in `SPRING_PROFILES_INCLUDE`
  (`microservice.springProfiles`, `k8s` first).
- **No option variables:** Options MUST NOT pass settings as environment variables.
- **Restart:** Each Secret with a configuration file MUST carry the label `spring.cloud.kubernetes.secret: "true"`
  and the annotation `spring.cloud.kubernetes.secret.apps`, so that the Configuration Watcher restarts the
  application.
- **Actuator:** The Spring Boot Actuator MUST NOT run on the application port. `management.server.port` is always
  set: `metrics.port` with `metrics.enabled`, otherwise `8081` (ADR-007).
- **Shared properties:** Properties that several applications read use the prefix `kp.`, for example
  `kp.sso.roles-claim`.

### III. Secrets (CRITICAL)

- **Read only:** The chart MUST only read Bitwarden secrets. It MUST NOT write them: no `PushSecret`, no
  `ClusterPushSecret`, and no write access for the machine account of the secret store (ADR-004).
- **References:** Values hold the Bitwarden UUID of a secret, never the secret itself. People create the secrets by
  hand.
- **Operator secrets:** Credentials that operators generate in the namespace (CloudNativePG, RabbitMQ Messaging
  Topology Operator) stay in the cluster. The secret reader grants External Secrets access to these Secrets only.
- **Escaping:** Values from secrets MUST enter a configuration file through `toJson` in the External Secrets template
  (`{{ .<key> | toJson }}`), so that the file stays valid YAML for every value.
- **No secrets in Git:** Commits MUST NOT contain secret values, tokens, or private contact data.

### IV. Rendering and Argo CD

- **Deterministic output:** The same values MUST render the same resources. Templates MUST NOT use random or time
  functions of Helm, because Argo CD would see a change on every sync.
- **Fail early:** Invalid or missing required values MUST stop the rendering with `fail` or `required` and a message
  that names the value.
- **Upstream charts:** Subcharts and the resources of operators MUST NOT be forked or patched around. Wait for the
  upstream release instead.
- **Compatibility:** An incompatible change of values, resource names, or configuration files is a breaking change.
  It MUST be marked with `!` in the commit message and described in `docs/modules/ROOT/pages/upgrading.adoc`.

### V. Testing and Verification (NON-NEGOTIABLE)

- **Rendering checks:** Every option MUST have `helm/tests/render-<name>.sh` (ADR-005). It checks the defaults,
  typical values, special cases, and every rejected value.
- **Complete structures:** Checks SHOULD parse the output as YAML and compare complete structures, not single lines.
  Secret templates are checked with values that need escaping.
- **Every change tested:** Every feature and fix MUST add or adapt checks. Existing checks MUST NOT be weakened or
  deleted without the explicit approval of the project owner.
- **Proof:** A new check SHOULD be shown to catch its target error, for example by breaking the template once.
- **Gate:** All rendering checks and `helm lint helm` MUST pass before a commit. Build the dependencies first with
  `helm dependency build helm`.

---

## 3. Workflow and Quality Gates

1. **ADRs First:** Architectural changes require an accepted ADR in
   `docs/modules/arc42/pages/09_architecture_decisions` before merging the implementation (ADR-001). Accepted ADRs
   change in place; each change adds a row to the `Changelog` section of the ADR. ADRs contain no amendment sections.
2. **Buildable:** Every commit MUST leave the chart passing `helm lint` and all rendering checks.
3. **Documentation Sync:** Every new or changed value MUST be documented in `helm/values.yaml` and in the user
   documentation `docs/modules/ROOT`. Keep `docs/modules/arc42` aligned with the ADRs.
4. **Mandatory ADR Lookup:** The summaries in section 2 do not replace the ADRs. Before changing secrets, the
   configuration files, the layout of the templates, the tests, or the release process, read the full current ADR.
   If no ADR covers the decision, draft one with `_template.adoc` before the implementation.
5. **Mandatory Concept Compliance:** The concepts in `docs/modules/arc42/pages/08_concepts/` are binding. Deviate only
   for overriding, clearly stated reasons that the project owner confirms explicitly.
6. **Larger changes on branches:** A larger change is developed on a branch of its own; agents use a git worktree.
   Before the merge, rebase the branch onto `main` and run all checks. Merge it as one squash commit.
7. **Sign-off:** All commits require Git sign-off (`git commit -s`), taken from the Git configuration. Never type a
   name or an address into a sign-off.

---

## 4. ADR Index (`docs/modules/arc42/pages/09_architecture_decisions/`)

| ADR | File |
| :-- | :--- |
| 001 | `001_technical-writing-and-adrs.adoc` |
| 002 | `002_one-template-file-per-option.adoc` |
| 003 | `003_spring-configuration-files.adoc` |
| 004 | `004_secrets-read-only-from-bitwarden.adoc` |
| 005 | `005_rendering-checks.adoc` |
| 006 | `006_releases-with-release-please-and-oci.adoc` |
| 007 | `007_actuator-on-management-port.adoc` |
| 008 | `008_order-of-the-database-update.adoc` |

> This index MUST be kept in sync whenever an ADR is added, renamed, or superseded. Also update `_include.adoc`,
> `_nav.adoc`, and `index.adoc` of the chapter.

---

## 5. Concept Index (`docs/modules/arc42/pages/08_concepts/`)

| Topic | File |
| :--- | :--- |
| Testing (rendering checks) | `testing.adoc` |
| Release workflow (commit, release pull request, publication to Quay) | `release-workflow.adoc` |
| Technical writing | `technical-writing.adoc` |

> This index MUST be kept in sync whenever a concept page is added, renamed, or superseded.

---

## 6. Agent Handling

1. Use subagents when appropriate.
2. Subagents MUST be given the context of this constitution and the relevant ADRs and concepts.
3. Subagents MUST follow the same rules, including the confirmation of the project owner for any deviation.
4. Subagents MUST report their findings to the main agent, which makes the final decision.

---

## 7. Versioning

1. This constitution is versioned separately from the chart.
2. The chart uses Semantic Versioning. release-please derives each version from the Conventional Commits on `main`
   and writes `helm/CHANGELOG.md` (ADR-006). The version in `helm/Chart.yaml` and the changelog MUST NOT be changed by hand.
3. Merging the release pull request creates the tag `v<version>` and publishes the chart to
   `oci://quay.io/kaiserpfalzedv/helm/microservice`.
4. Use Conventional Commits: `<type>(<scope>): <description>`, where `<type>` is one of `feat`, `fix`, `perf`,
   `deps`, `revert`, `chore`, `docs`, `style`, `refactor`, `test`, `build`, or `ci`. Only `feat`, `fix`, `perf`,
   `deps`, `revert`, and incompatible changes trigger a release. The scope names the option, for example
   `feat(sso): ...`.

---

## 8. Language

The concept `docs/modules/arc42/pages/08_concepts/technical-writing.adoc` and ADR-001 define the writing standard.
They decide every question that this section leaves open.

1. **Scope:** The arc42 pages including ADRs and concepts, the user documentation, `README.md`, `helm/README.md`,
   `CONTRIBUTING.md`, `SECURITY.md`, `.github/SUPPORT.md`, this constitution, and the comments in `values.yaml` MUST
   follow the concept. Template comments, commit messages, and pull request descriptions SHOULD follow it.
2. **British English:** Write British English (en-GB) with the serial (Oxford) comma. Names from code keep their
   spelling.
3. **Words and sentences:** Choose short, common words. Write one statement in each sentence, on average 20 words or
   fewer; split sentences longer than 30 words. Use active voice when the actor matters.
4. **Terms:** Use one term for one thing. Write names of values, templates, resources, and properties exactly as in
   the code, in monospace.
5. **Requirements:** Write the keywords of BCP 14 in capitals: MUST, MUST NOT, SHOULD, SHOULD NOT, and MAY.
6. **Lists and instructions:** Use numbered lists for steps, with one action in each step. Write placeholders as
   `<name>`.
7. **Numbers and dates:** Write dates as `YYYY-MM-DD` and values from code as numerals in monospace.
8. **Structure:** Headings are short noun phrases in title case. Each page starts with a short introduction. Place
   `include::partial$config.adoc[]` directly below the page title. Write empty table cells as `./.`.
9. **Commits:** Documentation changes use the Conventional Commits type `docs`.

**Version**: 1.0.0 | **Ratified**: 2026-12-25
