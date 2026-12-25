---
description: "Search logs, manage log pipelines, configure retention, and create log-based alerts"
argument-hint: "search|pipeline|retention|alerts [options]"
---

# /logs

Search logs, manage pipelines, configure retention, and create log-based alerts.

## Usage

```
/logs search|pipeline|retention|alerts [options]
```

## Actions

### `search`
Tail and query logs in Loki with LogCLI and LogQL.

```bash
# Tail production logs via LogCLI
logcli --addr=http://loki:3100 tail '{app="myapp",namespace="production"}'

# Search for errors in last hour
logcli query '{app="myapp"} |= "ERROR"' --since=1h --limit=100
```

```logql
# All error logs from payment service in last 15m
{app="payment-api", namespace="production"} |= "ERROR"

# Parse JSON and filter by HTTP status
{app="api", namespace="production"}
  | json
  | http_status >= 500
  | line_format "{{.level}} {{.message}} status={{.http_status}}"

# Count error rate per service (metric query)
sum by (app) (
  rate({namespace="production"} |= "ERROR" [5m])
)

# P99 request duration from structured logs
quantile_over_time(0.99,
  {app="api"} | json | unwrap duration_ms [5m]
) by (app)

# Find slow queries (>1s)
{app="api"} | json | duration_ms > 1000
```

Keep Loki labels low in cardinality: use `app`, `namespace`, `level`, `environment` and `region` as labels, and put `user_id`, `request_id`, `trace_id` and `session_id` in the log line.

### `pipeline`
Choose a collector, check that it runs, and sample noisy levels.

- **Fluent Bit**: Default choice for Kubernetes node-level collection.
- **Fluentd**: Use when you need complex Ruby plugins or an aggregation tier.
- **Vector**: Use when you need complex log transformations (VRL language), fan-out, or sampling logic.
- **Promtail**: Use when you're already on the Grafana/Loki stack and don't need multi-sink.

```bash
# Check Fluent Bit pipeline metrics
kubectl exec -n logging daemonset/fluent-bit -- \
  curl -s http://localhost:2020/api/v1/metrics/prometheus
```

```toml
# vector.toml: sample debug logs, keep all errors
[transforms.level_router]
type = "route"
inputs = ["kubernetes"]
[transforms.level_router.route]
  debug = '.level == "debug" || .level == "trace"'
  important = '.level == "error" || .level == "warn" || .level == "info"'

[transforms.sample_debug]
type = "sample"
inputs = ["level_router.debug"]
rate = 20   # Keep 1 in 20 debug/trace logs

[sinks.loki]
type = "loki"
inputs = ["sample_debug", "level_router.important"]
endpoint = "http://loki:3100"
[sinks.loki.labels]
  app = "{{ kubernetes.pod_labels.app }}"
  namespace = "{{ kubernetes.pod_namespace }}"
  level = "{{ level }}"
```

Always sample debug/trace logs in production. Never sample error/critical logs. The `log-engineer` agent holds the full Fluent Bit, Promtail and Vector configs, and the `log-patterns` skill holds the Fluent Bit DaemonSet.

### `retention`
Set how long logs are kept in Loki and in OpenSearch.

```yaml
# loki-config.yaml
limits_config:
  retention_period: 30d
```

```bash
# Force Loki retention to apply
curl -X POST http://loki:3100/loki/api/v1/admin/compaction
```

```bash
# ISM policy: hot -> warm -> delete
# 7 days hot (SSD), 30 days warm (HDD), delete at 90 days
cat << 'EOF' > ism-policy.json
{
  "policy": {
    "description": "logs-lifecycle",
    "default_state": "hot",
    "states": [
      {
        "name": "hot",
        "actions": [{"rollover": {"min_doc_count": 1000000, "min_size": "50gb"}}],
        "transitions": [{"state_name": "warm", "conditions": {"min_index_age": "7d"}}]
      },
      {
        "name": "warm",
        "actions": [{"replica_count": {"number_of_replicas": 0}}, {"index_priority": {"priority": 1}}],
        "transitions": [{"state_name": "delete", "conditions": {"min_index_age": "90d"}}]
      },
      {
        "name": "delete",
        "actions": [{"delete": {}}],
        "transitions": []
      }
    ]
  }
}
EOF

curl -X PUT "https://opensearch:9200/_plugins/_ism/policies/logs-lifecycle" \
  -H "Content-Type: application/json" -d @ism-policy.json
```

### `alerts`
Alert on a LogQL expression with a Grafana rule.

```logql
# Log-based alert: >5 errors/min triggers alert
sum(rate({app="payment-api", namespace="production"} |= "ERROR" [1m])) > 5
```

```hcl
# Grafana alert rule (via Terraform)
resource "grafana_rule_group" "log_alerts" {
  name             = "log-error-alerts"
  folder_uid       = grafana_folder.alerts.uid
  interval_seconds = 60

  rule {
    name      = "High Error Rate"
    condition = "C"

    data {
      ref_id = "A"
      datasource_uid = "loki-uid"
      model = jsonencode({
        expr = "sum(rate({app=\"payment-api\",namespace=\"production\"} |= \"ERROR\" [5m]))"
      })
    }

    data {
      ref_id     = "C"
      datasource_uid = "__expr__"
      model = jsonencode({
        type       = "threshold"
        conditions = [{evaluator = {params = [0.1], type = "gt"}}]
      })
    }

    annotations = {
      summary     = "High error rate in {{ $labels.app }}"
      description = "Error rate: {{ $values.A.Value | humanize }} errors/sec"
      runbook_url = "https://wiki.example.com/runbooks/high-error-rate"
    }

    no_data_state  = "NoData"
    exec_err_state = "Error"
    for            = "5m"
  }
}
```
