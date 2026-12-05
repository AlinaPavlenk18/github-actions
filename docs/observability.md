# Observability: app.alina-test.pp.ua

How to tell whether production is up, erroring and fast, without SSH.

## Where to look

| Question | Tool | Link / location |
|---|---|---|
| **Is it up?** | UptimeRobot keyword monitor on `https://app.alina-test.pp.ua/health/db` (expects `"status":"ok"`, every 5 min) | [UptimeRobot monitor](https://dashboard.uptimerobot.com/monitors/804924371) |
| **Is it erroring?** | Sentry project `gha-ci-lab` (environment `production`, release = git SHA) | [Sentry `gha-ci-lab`](https://alina-pavlenko.sentry.io/issues/?project=4512550864748624) |
| | 5xx count and error rate (from app logs) | CloudWatch dashboard `gha-ci-lab-prod` |
| **How fast is it?** | Request latency p50 / p95 (from app logs) | CloudWatch dashboard `gha-ci-lab-prod` |
| **Is the host OK?** | CPU (`AWS/EC2 CPUUtilization`), memory and disk (`CWAgent`) | CloudWatch dashboard `gha-ci-lab-prod` |
| **What exactly happened?** | Container logs (one JSON line per request) | CloudWatch Logs `/gha-ci-lab/app`, streams `gha-ci-lab-app-blue` / `-green` |

## Data flow

```
App container (blue/green) ──stdout JSON──▶ Docker awslogs driver ──▶ CloudWatch Logs /gha-ci-lab/app (14 days)
                                                                          │ metric filters
                                                                          ▼
                                                     GhaCiLab: RequestLatencyMs, RequestCount, Errors5xx
EC2 host ──CloudWatch Agent──▶ CWAgent: mem_used_percent, disk_used_percent
EC2 ──────────────────────────▶ AWS/EC2: CPUUtilization
App exceptions ──@sentry/node──▶ Sentry
UptimeRobot (external) ──HTTPS──▶ /health/db
```

Log line example (no secrets, no request bodies):

```json
{"ts":"2026-12-06T10:15:30.123Z","level":"info","msg":"request","method":"GET","path":"/","status":200,"duration_ms":2.4,"color":"green"}
```

`/health` (Docker HEALTHCHECK every 10 s) is not logged, to keep logs and latency stats meaningful.

## Alerts

| Alert | Condition | Channel | Owner action |
|---|---|---|---|
| CloudWatch alarm `gha-ci-lab-5xx-spike` | `Errors5xx` sum ≥ 5 in 1 minute | SNS topic `gha-ci-lab-alerts` → email (ALARM and OK) | Open dashboard → "Latest 5xx" widget → Sentry issue → roll back if it started with a deploy (`docs/rollback-runbook.md`) |
| UptimeRobot `app /health/db` | keyword `"status":"ok"` missing or HTTP error | email | Check dashboard and logs; if the DB is unreachable, check RDS / local Postgres |
| Sentry issue alert | new issue in `production` | email | Triage the stack trace; link to the release (git SHA) |
| GitHub Actions | failed workflow run (e.g. Deploy Production blocked by a gate) | email | The previous colour keeps serving; read the failed gate in the run log |

## Testing the alert path

From the VM only (NGINX returns 403 for `/debug/` from anywhere else):

```bash
for i in $(seq 1 10); do
  curl -s -o /dev/null -w "%{http_code} " --resolve app.alina-test.pp.ua:443:127.0.0.1 [https://app.alina-test.pp.ua/debug/error](https://app.alina-test.pp.ua/debug/error)
done
```

Expected within 1–3 minutes: Sentry issue with 10 events, email "ALARM: gha-ci-lab-5xx-spike", dashboard spike; later email "OK".

Last test: `2026-12-05 21:24 UTC` · ALARM received `21:25 UTC` · OK received `<HH:MM UTC>` · Sentry issue <https://alina-pavlenko.sentry.io/issues/166040053/>.

## Useful Logs Insights queries (group `/gha-ci-lab/app`)

Recent requests:

```
fields @timestamp, status, method, path, duration_ms, color
| filter msg = "request"
| sort @timestamp desc
| limit 50
```

Errors only:

```
fields @timestamp, status, path, color, msg
| filter level = "error"
| sort @timestamp desc
| limit 50
```

Latency and volume per 5 minutes:

```
filter msg = "request"
| stats count(*) as requests, avg(duration_ms) as avg_ms, pct(duration_ms, 95) as p95_ms by bin(5m)
```

Compare colours during a blue/green switch:

```
filter msg = "request"
| stats count(*) as requests, pct(duration_ms, 95) as p95_ms by color, bin(1m)
```

## Configuration

| Item | Where |
|---|---|
| Log shipping | `deploy/docker-compose.yml` → `logging.driver: awslogs` (region `eu-central-1`, group `/gha-ci-lab/app`, non-blocking) |
| IAM | EC2 role `gha-ci-lab-ec2-ssm-read` + managed policy `CloudWatchAgentServerPolicy` |
| Host metrics | `/opt/aws/amazon-cloudwatch-agent/etc/amazon-cloudwatch-agent.json` on the VM |
| Metric filters | `request-latency`, `request-count`, `errors-5xx` on `/gha-ci-lab/app` |
| Dashboard | CloudWatch `gha-ci-lab-prod` |
| Alarm | `gha-ci-lab-5xx-spike` → SNS `gha-ci-lab-alerts` |
| Sentry | DSN in GitHub environment `production` variable `SENTRY_DSN`; `release` = `APP_VERSION` (git SHA) |
| Test route | `/debug/error`, allowed only from 127.0.0.1 by NGINX |

## Alternatives considered

| Option | When it fits |
|---|---|
| Grafana + Loki + Prometheus (self-hosted) | Several hosts or clouds, no vendor lock-in; needs its own VM and maintenance |
| Grafana Cloud free tier | Same stack, hosted; good for multi-cloud |
| Dozzle | Quick live log view on one Docker host; not central, no retention or alerts |
| Better Stack / Datadog | Paid; uptime, logs, APM and on-call in one place |