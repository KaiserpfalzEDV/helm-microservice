#!/usr/bin/env bash
# Copyright (c) 2026 Roland T. Lichti
# SPDX-License-Identifier: Apache-2.0
# Rendering checks for messaging.subscriptions: queues, bindings, dead letters, retries, the read permission,
# application-messaging.yaml, the alerts, and every rejected value.
set -euo pipefail

chart="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

fail() {
  echo "$1" >&2
  exit 1
}

render() {
  local out="$1"
  shift
  helm template sub-test "$chart" --namespace torganized-play \
    --set fullnameOverride=sub-test \
    --set messaging.enabled=true \
    --set messaging.vhost=torganized-play \
    --set messaging.prefix=torg-codex \
    "$@" > "$out"
}

# Writes the values file with a DCIS consumer (group) and the cluster events of the Torg Codex (broadcast).
cat > "$work/values.yaml" <<'YAML'
messaging:
  exchanges:
    - name: torg-codex.events
  subscriptions:
    - name: dcis-events
      exchange: dcis.events
      routingKeys:
        - dcis.mission.*
        - dcis.user-profile.#
    - name: cluster-events
      exchange: torg-codex.events
      delivery: broadcast
      maxAge: 10m
      routingKeys:
        - torg-codex.cluster.#
YAML

# Without subscriptions nothing changes: the read permission stays the plain prefix expression, no alert rule exists.
render "$work/none.yaml" --set monitor.enabled=true
python3 - "$work/none.yaml" <<'PY' || fail "Without subscriptions the output must stay as before"
import sys, yaml
docs = [d for d in yaml.safe_load_all(open(sys.argv[1])) if d]
permission = next(d for d in docs if d["kind"] == "Permission")
assert permission["spec"]["permissions"] == {"configure": "^$", "write": "^torg-codex\\..*", "read": "^torg-codex\\..*"}, permission
assert not [d for d in docs if d["kind"] == "PrometheusRule" and d["metadata"]["name"] == "sub-test-messaging"]
assert not [d for d in docs if d["kind"] in ("Queue", "Exchange", "Binding")]
PY

render "$work/sub.yaml" -f "$work/values.yaml" --set monitor.enabled=true
python3 - "$work/sub.yaml" <<'PY' || fail "Subscription resources differ from the expectation"
import sys, yaml
docs = [d for d in yaml.safe_load_all(open(sys.argv[1])) if d]

def by(kind):
    return {d["metadata"]["name"]: d for d in docs if d["kind"] == kind}

def spec(kind, name):
    return by(kind)[name]["spec"]

cluster = {"name": "rabbitmq", "namespace": "messaging"}
ignored = ("rabbitmqClusterReference", "vhost", "durable", "autoDelete")

# Permission: least privilege, the prefix only; the operator creates the bindings of the source exchange.
permission = spec("Permission", "sub-test")["permissions"]
assert permission == {"configure": "^$", "write": "^torg-codex\\..*", "read": "^torg-codex\\..*"}, permission

# Group: quorum queue with dead lettering through the default exchange.
main = spec("Queue", "sub-test-torg-codex-dcis-events")
assert main["name"] == "torg-codex.dcis-events" and main["type"] == "quorum", main
assert main["durable"] is True and main["autoDelete"] is False and main["vhost"] == "torganized-play", main
assert main["arguments"] == {"x-dead-letter-exchange": "", "x-dead-letter-routing-key": "torg-codex.dcis-events.dlq"}, main
assert main["rabbitmqClusterReference"] == cluster, main
dlq = spec("Queue", "sub-test-torg-codex-dcis-events-dlq")
assert dlq["name"] == "torg-codex.dcis-events.dlq" and dlq["type"] == "quorum", dlq
# A quorum queue drops a message at its delivery limit unless it dead-letters: high limit, then the parking queue.
assert dlq["arguments"] == {"x-delivery-limit": 1000, "x-dead-letter-exchange": "torg-codex.dcis-events.retry",
                            "x-dead-letter-routing-key": "torg-codex.dcis-events.parked"}, dlq

# Retry: one direct exchange, five queues with the TTL in milliseconds back to the main queue, one binding each.
retry_exchange = spec("Exchange", "sub-test-torg-codex-dcis-events-retry")
assert retry_exchange["name"] == "torg-codex.dcis-events.retry" and retry_exchange["type"] == "direct", retry_exchange
ttl = [5000, 26000, 135000, 695000, 3600000]
for number, millis in enumerate(ttl, 1):
    queue = spec("Queue", f"sub-test-torg-codex-dcis-events-retry-{number}")
    assert queue["name"] == f"torg-codex.dcis-events.retry.{number}" and queue["type"] == "quorum", queue
    assert queue["arguments"] == {"x-message-ttl": millis, "x-dead-letter-exchange": "",
                                  "x-dead-letter-routing-key": "torg-codex.dcis-events"}, queue
    binding = spec("Binding", f"sub-test-torg-codex-dcis-events-r{number}")
    assert {k: v for k, v in binding.items() if k not in ignored} == {
        "source": "torg-codex.dcis-events.retry", "destination": f"torg-codex.dcis-events.retry.{number}",
        "destinationType": "queue", "routingKey": f"torg-codex.dcis-events.retry.{number}"}, binding

# Parking queue: no TTL, no dead-lettering, bound to the retry exchange with its own name.
parked = spec("Queue", "sub-test-torg-codex-dcis-events-parked")
assert parked["name"] == "torg-codex.dcis-events.parked" and parked["type"] == "quorum" and "arguments" not in parked, parked
binding = spec("Binding", "sub-test-torg-codex-dcis-events-p0")
assert {k: v for k, v in binding.items() if k not in ignored} == {
    "source": "torg-codex.dcis-events.retry", "destination": "torg-codex.dcis-events.parked",
    "destinationType": "queue", "routingKey": "torg-codex.dcis-events.parked"}, binding

# Group bindings: one per routing key from the foreign exchange.
for index, key in enumerate(["dcis.mission.*", "dcis.user-profile.#"]):
    binding = spec("Binding", f"sub-test-torg-codex-dcis-events-b{index}")
    assert {k: v for k, v in binding.items() if k not in ignored} == {
        "source": "dcis.events", "destination": "torg-codex.dcis-events", "destinationType": "queue",
        "routingKey": key}, binding

# Broadcast: stream with retention, no dead letter, no retry.
stream = spec("Queue", "sub-test-torg-codex-cluster-events")
assert stream["name"] == "torg-codex.cluster-events" and stream["type"] == "stream", stream
assert stream["arguments"] == {"x-max-age": "10m", "x-stream-max-segment-size-bytes": 10000000}, stream
binding = spec("Binding", "sub-test-torg-codex-cluster-events-b0")
assert binding["source"] == "torg-codex.events" and binding["routingKey"] == "torg-codex.cluster.#", binding
names = set(by("Queue"))
assert not [n for n in names if n.startswith("sub-test-torg-codex-cluster-events-")], names
assert "sub-test-torg-codex-cluster-events-retry" not in by("Exchange")
# The explicit exchange still renders.
assert spec("Exchange", "sub-test-torg-codex-events")["name"] == "torg-codex.events"

# All resources have unique names per kind and the labels of the topology resources.
for kind in ("Queue", "Exchange", "Binding"):
    items = [d["metadata"]["name"] for d in docs if d["kind"] == kind]
    assert len(items) == len(set(items)), (kind, items)
for d in docs:
    if d["kind"] in ("Queue", "Exchange", "Binding"):
        assert d["metadata"]["labels"]["app.kubernetes.io/component"] == "messaging", d
        assert "app.kubernetes.io/version" not in d["metadata"]["labels"], d
PY

# application-messaging.yaml: the Spring Cloud Stream bindings and the subscriptions of the library.
SECRET="$(awk '/^kind: ExternalSecret/{k=1} k' "$work/sub.yaml" | python3 -c '
import sys, yaml
for d in yaml.safe_load_all(sys.stdin):
    if d and d["kind"] == "ExternalSecret" and d["metadata"]["name"] == "sub-test-messaging":
        print(d["spec"]["target"]["template"]["data"]["application-messaging.yaml"])
')" python3 - <<'PY' || fail "application-messaging.yaml differs from the expectation"
import json, os, re, yaml
content = os.environ["SECRET"]
content = re.sub(r"\{\{ \.(\w+) \| toJson \}\}", lambda m: json.dumps(m.group(1)), content)
config = yaml.safe_load(content)
assert "stream" not in config["spring"]["rabbitmq"], config
stream = config["spring"]["cloud"]["stream"]
assert stream["bindings"] == {
    "dcis-events-in-0": {"destination": "dcis.events", "group": "torg-codex.dcis-events"},
    "dcis-events-dlq-in-0": {"destination": "torg-codex.dcis-events.dlq", "group": "torg-codex.dcis-events.dlq",
                             "consumer": {"max-attempts": 1}},
    "cluster-events-in-0": {"destination": "torg-codex.events", "group": "torg-codex.cluster-events"}}, stream
common = {"declare-exchange": False, "bind-queue": False, "queue-name-group-only": True, "auto-bind-dlq": False}
assert stream["rabbit"]["bindings"] == {
    "dcis-events-in-0": {"consumer": common},
    "dcis-events-dlq-in-0": {"consumer": {**common, "acknowledge-mode": "MANUAL", "prefetch": 1}},
    "cluster-events-in-0": {"consumer": {**common, "prefetch": 100, "requeue-rejected": False}}}, stream
subs = config["torg"]["events"]["subscriptions"]
assert subs["dcis-events"] == {
    "exchange": "dcis.events", "delivery": "group", "queue": "torg-codex.dcis-events",
    "routing-keys": ["dcis.mission.*", "dcis.user-profile.#"],
    "dead-letter-queue": "torg-codex.dcis-events.dlq",
    "retry": {"enabled": True, "exchange": "torg-codex.dcis-events.retry",
              "queue-prefix": "torg-codex.dcis-events.retry.",
              "parking-queue": "torg-codex.dcis-events.parked",
              "parking-routing-key": "torg-codex.dcis-events.parked",
              "delays": ["PT5S", "PT26S", "PT2M15S", "PT11M35S", "PT1H"]}}, subs
assert subs["cluster-events"] == {
    "exchange": "torg-codex.events", "delivery": "broadcast", "queue": "torg-codex.cluster-events",
    "routing-keys": ["torg-codex.cluster.#"]}, subs
PY

# Alerts: broker metrics per retry level above the threshold, dropped counter, dead-letter queue.
python3 - "$work/sub.yaml" <<'PY' || fail "The PrometheusRule differs from the expectation"
import sys, yaml
docs = [d for d in yaml.safe_load_all(open(sys.argv[1])) if d]
rule = next(d for d in docs if d["kind"] == "PrometheusRule" and d["metadata"]["name"] == "sub-test-messaging")
rules = {r["alert"]: r for r in rule["spec"]["groups"][0]["rules"]}
assert list(rules) == ["MessagingDeadLetterQueueNotEmpty", "MessagingRetriedRepeatedly", "MessagingParkedMessages",
                       "MessagingDeadLetterDropped"], list(rules)
retried = rules["MessagingRetriedRepeatedly"]
assert retried["labels"] == {"severity": "warning", "subscription": "dcis-events"}, retried
assert retried["for"] == "1m"
assert retried["expr"].strip() == (
    'sum by (namespace, vhost, queue) (rabbitmq_detailed_queue_messages{namespace="messaging",'
    'vhost="torganized-play",queue=~`torg-codex\\.dcis-events\\.retry\\.(3|4|5)`}) > 0'), retried["expr"]
dropped = rules["MessagingDeadLetterDropped"]
assert dropped["labels"] == {"severity": "critical"}, dropped
assert dropped["expr"].strip() == (
    'sum by (namespace) (increase(torg_events_dead_letter_dropped_total{namespace="torganized-play",'
    'job="sub-test"}[15m])) > 0'), dropped["expr"]
dlq = rules["MessagingDeadLetterQueueNotEmpty"]
assert dlq["for"] == "10m" and dlq["labels"]["severity"] == "warning", dlq
assert 'queue="torg-codex.dcis-events.dlq"' in dlq["expr"], dlq["expr"]
PY
render "$work/nomonitor.yaml" -f "$work/values.yaml"
if grep -q 'kind: PrometheusRule' "$work/nomonitor.yaml"; then fail "No PrometheusRule without monitor.enabled"; fi

# Options: no dead letter, no retry, own delays, alert settings, extra arguments, an explicit read permission.
cat > "$work/options-values.yaml" <<'YAML'
monitor:
  enabled: true
messaging:
  permissions:
    read: "^custom$"
  alerts:
    retriesBeforeWarning: 1
    droppedSeverity: warning
  subscriptions:
    - name: plain
      exchange: dcis.events
      deadLetter: false
      routingKeys: ["dcis.#"]
    - name: norretry
      exchange: dcis.events
      retry:
        enabled: false
      routingKeys: ["dcis.#"]
    - name: fan
      exchange: dcis.events
      delivery: broadcast
      prefetch: 20
      routingKeys: ["dcis.#"]
    - name: nopark
      exchange: dcis.events
      deadLetterDeliveryLimit: 50
      retry:
        park: false
        delays: ["1s"]
      routingKeys: ["dcis.#"]
    - name: quick
      exchange: dcis.events
      retry:
        delays: ["500ms", "1m30s", "1d"]
      queueArguments:
        x-delivery-limit: 5
        x-dead-letter-routing-key: custom.dlq
      routingKeys: ["dcis.#"]
YAML
render "$work/options.yaml" -f "$work/options-values.yaml"
python3 - "$work/options.yaml" <<'PY' || fail "The options differ from the expectation"
import sys, yaml
docs = [d for d in yaml.safe_load_all(open(sys.argv[1])) if d]
queues = {d["metadata"]["name"]: d["spec"] for d in docs if d["kind"] == "Queue"}
assert sorted(queues) == sorted([
    "sub-test-torg-codex-plain", "sub-test-torg-codex-norretry", "sub-test-torg-codex-norretry-dlq",
    "sub-test-torg-codex-fan", "sub-test-torg-codex-nopark", "sub-test-torg-codex-nopark-dlq",
    "sub-test-torg-codex-nopark-retry-1", "sub-test-torg-codex-quick", "sub-test-torg-codex-quick-dlq",
    "sub-test-torg-codex-quick-parked", "sub-test-torg-codex-quick-retry-1", "sub-test-torg-codex-quick-retry-2", "sub-test-torg-codex-quick-retry-3"]), sorted(queues)
assert "arguments" not in queues["sub-test-torg-codex-plain"], queues["sub-test-torg-codex-plain"]
assert queues["sub-test-torg-codex-norretry"]["arguments"]["x-dead-letter-routing-key"] == "torg-codex.norretry.dlq"
assert queues["sub-test-torg-codex-norretry-dlq"]["arguments"] == {"x-delivery-limit": 1000}, queues["sub-test-torg-codex-norretry-dlq"]
assert queues["sub-test-torg-codex-nopark-dlq"]["arguments"] == {"x-delivery-limit": 50}, queues["sub-test-torg-codex-nopark-dlq"]
assert queues["sub-test-torg-codex-quick-dlq"]["arguments"]["x-dead-letter-routing-key"] == "torg-codex.quick.parked"
assert queues["sub-test-torg-codex-quick"]["arguments"] == {
    "x-dead-letter-exchange": "", "x-dead-letter-routing-key": "custom.dlq", "x-delivery-limit": 5}, queues["sub-test-torg-codex-quick"]
assert [queues[f"sub-test-torg-codex-quick-retry-{n}"]["arguments"]["x-message-ttl"] for n in (1, 2, 3)] == [500, 90000, 86400000]
permission = next(d for d in docs if d["kind"] == "Permission")["spec"]["permissions"]
assert permission["read"] == "^custom$" and permission["write"] == "^torg-codex\\..*", permission
exchanges = [d["spec"]["name"] for d in docs if d["kind"] == "Exchange"]
assert exchanges == ["torg-codex.nopark.retry", "torg-codex.quick.retry"], exchanges
assert not [d for d in docs if d["kind"] == "Binding" and d["spec"]["routingKey"] == "torg-codex.nopark.parked"]
rule = next(d for d in docs if d["kind"] == "PrometheusRule" and d["metadata"]["name"] == "sub-test-messaging")
alerts = [(r["alert"], r["labels"].get("subscription")) for r in rule["spec"]["groups"][0]["rules"]]
assert alerts == [("MessagingDeadLetterQueueNotEmpty", "norretry"), ("MessagingDeadLetterQueueNotEmpty", "nopark"),
                  ("MessagingDeadLetterQueueNotEmpty", "quick"), ("MessagingRetriedRepeatedly", "quick"),
                  ("MessagingParkedMessages", "quick"), ("MessagingDeadLetterDropped", None)], alerts
parkedalert = next(r for r in rule["spec"]["groups"][0]["rules"] if r["alert"] == "MessagingParkedMessages")
assert parkedalert["for"] == "5m" and parkedalert["labels"] == {"severity": "warning", "subscription": "quick"}, parkedalert
assert parkedalert["expr"].strip() == (
    'sum by (namespace, vhost, queue) (rabbitmq_detailed_queue_messages{namespace="messaging",'
    'vhost="torganized-play",queue="torg-codex.quick.parked"}) > 0'), parkedalert["expr"]
retried = next(r for r in rule["spec"]["groups"][0]["rules"] if r["alert"] == "MessagingRetriedRepeatedly")
assert retried["expr"].strip().endswith("retry\\.(2|3)`}) > 0"), retried["expr"]
dropped = next(r for r in rule["spec"]["groups"][0]["rules"] if r["alert"] == "MessagingDeadLetterDropped")
assert dropped["labels"]["severity"] == "warning", dropped
PY
# The dead-letter, retry, and prefetch settings follow the subscription; group consumers get no stream settings.
python3 - "$work/options.yaml" <<'PY' || fail "The application configuration of the options differs from the expectation"
import json, re, sys, yaml
docs = [d for d in yaml.safe_load_all(open(sys.argv[1])) if d]
es = next(d for d in docs if d["kind"] == "ExternalSecret" and d["metadata"]["name"] == "sub-test-messaging")
content = es["spec"]["target"]["template"]["data"]["application-messaging.yaml"]
content = re.sub(r"\{\{ \.(\w+) \| toJson \}\}", lambda m: json.dumps(m.group(1)), content)
config = yaml.safe_load(content)
assert "stream" not in config["spring"]["rabbitmq"], config
consumers = config["spring"]["cloud"]["stream"]["rabbit"]["bindings"]
assert "prefetch" not in consumers["plain-in-0"]["consumer"], consumers
dlq_consumer = {"declare-exchange": False, "bind-queue": False, "queue-name-group-only": True, "auto-bind-dlq": False,
                "acknowledge-mode": "MANUAL", "prefetch": 1}
assert consumers["quick-dlq-in-0"] == {"consumer": dlq_consumer}, consumers
assert consumers["nopark-dlq-in-0"] == {"consumer": dlq_consumer}, consumers
assert sorted(b for b in consumers if b.endswith("-dlq-in-0")) == ["nopark-dlq-in-0", "quick-dlq-in-0"], consumers
bound = config["spring"]["cloud"]["stream"]["bindings"]
assert bound["quick-dlq-in-0"] == {"destination": "torg-codex.quick.dlq", "group": "torg-codex.quick.dlq",
                                   "consumer": {"max-attempts": 1}}, bound
assert "consumer" not in bound["quick-in-0"] and "function" not in config["spring"]["cloud"], config["spring"]["cloud"]
assert consumers["fan-in-0"]["consumer"]["prefetch"] == 20, consumers
subs = config["torg"]["events"]["subscriptions"]
assert "dead-letter-queue" not in subs["plain"] and "retry" not in subs["plain"], subs["plain"]
assert subs["nopark"]["retry"] == {"enabled": True, "exchange": "torg-codex.nopark.retry",
                                   "queue-prefix": "torg-codex.nopark.retry.", "delays": ["PT1S"]}, subs["nopark"]
assert subs["quick"]["retry"]["parking-queue"] == "torg-codex.quick.parked", subs["quick"]
assert subs["quick"]["retry"]["parking-routing-key"] == "torg-codex.quick.parked", subs["quick"]
assert subs["norretry"]["retry"] == {"enabled": False} and subs["norretry"]["dead-letter-queue"] == "torg-codex.norretry.dlq", subs
assert subs["quick"]["retry"]["delays"] == ["PT0.500S", "PT1M30S", "PT24H"], subs["quick"]
PY

# Rejected values.
reject() {
  local message="$1"
  shift
  if render "$work/invalid.yaml" "$@" 2> "$work/error.txt"; then
    fail "Rendering must fail: $message"
  fi
  grep -qF -- "$message" "$work/error.txt" || fail "Error lacks '$message': $(cat "$work/error.txt")"
}

reject 'messaging.subscriptions[0].name is required' \
  --set 'messaging.subscriptions[0].exchange=a.events' --set 'messaging.subscriptions[0].routingKeys[0]=a.#'
reject 'must consist of lowercase letters, digits, and dashes' --set 'messaging.subscriptions[0].name=Bad.Name' \
  --set 'messaging.subscriptions[0].exchange=a.events' --set 'messaging.subscriptions[0].routingKeys[0]=a.#'
reject 'messaging.subscriptions[0].exchange is required' --set 'messaging.subscriptions[0].name=a' \
  --set 'messaging.subscriptions[0].routingKeys[0]=a.#'
reject 'messaging.subscriptions[0].routingKeys must list at least one routing key' \
  --set 'messaging.subscriptions[0].name=a' --set 'messaging.subscriptions[0].exchange=a.events'
reject 'routingKeys must contain non-empty strings only' \
  --set 'messaging.subscriptions[0].name=a' --set 'messaging.subscriptions[0].exchange=a.events' \
  --set 'messaging.subscriptions[0].routingKeys={}'
reject 'messaging.subscriptions[0].delivery "fanout" is unknown' \
  --set 'messaging.subscriptions[0].name=a' --set 'messaging.subscriptions[0].exchange=a.events' \
  --set 'messaging.subscriptions[0].routingKeys[0]=a.#' --set 'messaging.subscriptions[0].delivery=fanout'
reject 'deadLetter is not possible with delivery broadcast' \
  --set 'messaging.subscriptions[0].name=a' --set 'messaging.subscriptions[0].exchange=a.events' \
  --set 'messaging.subscriptions[0].routingKeys[0]=a.#' --set 'messaging.subscriptions[0].delivery=broadcast' \
  --set 'messaging.subscriptions[0].deadLetter=true'
reject 'maxAge is only for delivery broadcast' \
  --set 'messaging.subscriptions[0].name=a' --set 'messaging.subscriptions[0].exchange=a.events' \
  --set 'messaging.subscriptions[0].routingKeys[0]=a.#' --set 'messaging.subscriptions[0].maxAge=10m'
reject 'maxAge "ten" must be a number' \
  --set 'messaging.subscriptions[0].name=a' --set 'messaging.subscriptions[0].exchange=a.events' \
  --set 'messaging.subscriptions[0].routingKeys[0]=a.#' --set 'messaging.subscriptions[0].delivery=broadcast' \
  --set 'messaging.subscriptions[0].maxAge=ten'
reject 'deadLetterDeliveryLimit is only for delivery group' \
  --set 'messaging.subscriptions[0].name=a' --set 'messaging.subscriptions[0].exchange=a.events' \
  --set 'messaging.subscriptions[0].routingKeys[0]=a.#' --set 'messaging.subscriptions[0].delivery=broadcast' \
  --set 'messaging.subscriptions[0].deadLetterDeliveryLimit=10'
reject 'deadLetterDeliveryLimit 0 must be a positive number' \
  --set 'messaging.subscriptions[0].name=a' --set 'messaging.subscriptions[0].exchange=a.events' \
  --set 'messaging.subscriptions[0].routingKeys[0]=a.#' --set 'messaging.subscriptions[0].deadLetterDeliveryLimit=0'
reject 'prefetch is only for delivery broadcast' \
  --set 'messaging.subscriptions[0].name=a' --set 'messaging.subscriptions[0].exchange=a.events' \
  --set 'messaging.subscriptions[0].routingKeys[0]=a.#' --set 'messaging.subscriptions[0].prefetch=10'
reject 'prefetch 0 must be a positive number' \
  --set 'messaging.subscriptions[0].name=a' --set 'messaging.subscriptions[0].exchange=a.events' \
  --set 'messaging.subscriptions[0].routingKeys[0]=a.#' --set 'messaging.subscriptions[0].delivery=broadcast' \
  --set 'messaging.subscriptions[0].prefetch=0'
reject 'is used twice' \
  --set 'messaging.subscriptions[0].name=a' --set 'messaging.subscriptions[0].exchange=a.events' \
  --set 'messaging.subscriptions[0].routingKeys[0]=a.#' --set 'messaging.subscriptions[1].name=a' \
  --set 'messaging.subscriptions[1].exchange=b.events' --set 'messaging.subscriptions[1].routingKeys[0]=b.#'
reject 'messaging.queues declares "torg-codex.a"' \
  --set 'messaging.queues[0].name=torg-codex.a' --set 'messaging.subscriptions[0].name=a' \
  --set 'messaging.subscriptions[0].exchange=a.events' --set 'messaging.subscriptions[0].routingKeys[0]=a.#'
reject 'retry is only for delivery group' \
  --set 'messaging.subscriptions[0].name=a' --set 'messaging.subscriptions[0].exchange=a.events' \
  --set 'messaging.subscriptions[0].routingKeys[0]=a.#' --set 'messaging.subscriptions[0].delivery=broadcast' \
  --set 'messaging.subscriptions[0].retry.enabled=true'
reject 'retry needs deadLetter: true' \
  --set 'messaging.subscriptions[0].name=a' --set 'messaging.subscriptions[0].exchange=a.events' \
  --set 'messaging.subscriptions[0].routingKeys[0]=a.#' --set 'messaging.subscriptions[0].deadLetter=false' \
  --set 'messaging.subscriptions[0].retry.enabled=true'
cat > "$work/empty-values.yaml" <<'YAML'
messaging:
  subscriptions:
    - name: a
      exchange: a.events
      routingKeys: ["a.#"]
      retry:
        delays: []
YAML
reject 'retry.delays must list at least one delay' -f "$work/empty-values.yaml"
reject 'retry.park needs retry.enabled: true' \
  --set 'messaging.subscriptions[0].name=a' --set 'messaging.subscriptions[0].exchange=a.events' \
  --set 'messaging.subscriptions[0].routingKeys[0]=a.#' --set 'messaging.subscriptions[0].retry.enabled=false' \
  --set 'messaging.subscriptions[0].retry.park=true'
reject 'retry.park must be true or false' \
  --set 'messaging.subscriptions[0].name=a' --set 'messaging.subscriptions[0].exchange=a.events' \
  --set 'messaging.subscriptions[0].routingKeys[0]=a.#' --set 'messaging.subscriptions[0].retry.park=yes'
reject 'declares a retry resource of the subscription "a"' \
  --set 'messaging.queues[0].name=torg-codex.a.parked' --set 'messaging.subscriptions[0].name=a' \
  --set 'messaging.subscriptions[0].exchange=a.events' --set 'messaging.subscriptions[0].routingKeys[0]=a.#'
reject 'retry.delays contains soon' \
  --set 'messaging.subscriptions[0].name=a' --set 'messaging.subscriptions[0].exchange=a.events' \
  --set 'messaging.subscriptions[0].routingKeys[0]=a.#' --set 'messaging.subscriptions[0].retry.delays[0]=soon'
reject 'retry.delays contains 0s' \
  --set 'messaging.subscriptions[0].name=a' --set 'messaging.subscriptions[0].exchange=a.events' \
  --set 'messaging.subscriptions[0].routingKeys[0]=a.#' --set 'messaging.subscriptions[0].retry.delays[0]=0s'

echo "RabbitMQ subscriptions render successfully"
