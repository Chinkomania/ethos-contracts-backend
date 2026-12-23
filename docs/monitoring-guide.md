# Monitoring Guide

This guide ties together contract health, API availability, and error-rate
monitoring across `backend/src/metrics.rs`, `backend/src/custom_metrics.rs`,
and the on-chain `ttl_vault` event streams, so operators can detect issues
before users report them.

## Architecture

```
 backend API (metrics.rs, custom_metrics.rs) ──> /metrics (Prometheus text)
                                                        │
                                                        ▼
                                                  Prometheus
                                                 (monitoring/prometheus.yml)
                                                        │
                                            ┌───────────┴───────────┐
                                            ▼                       ▼
                                        Grafana                Alertmanager
                                  (monitoring/grafana-*.json)  (monitoring/alert_rules.yml)
```

## 1. Prometheus metrics collection

The backend exposes metrics in Prometheus text-exposition format via the
`Metrics::render()` / custom metrics registry in `backend/src/metrics.rs` and
`backend/src/custom_metrics.rs`. Key series:

| Metric | Source | Meaning |
|---|---|---|
| `ethos_protocol_vaults_total` | metrics.rs | Counter of vaults created |
| `ethos_protocol_checkins_total` | metrics.rs | Counter of check-ins |
| `ethos_protocol_releases_total` | metrics.rs | Counter of vault releases |
| `ethos_protocol_active_vaults` | metrics.rs | Gauge of currently active vaults |
| `ethos_protocol_request_errors_total` | metrics.rs | Counter of API request errors |
| `ethos_protocol_http_requests_total` | metrics.rs | Counter of all API requests |
| `ethos_protocol_contract_paused` | metrics.rs | Gauge, 1 if contract is paused |
| `ethos_protocol_credential_lifecycle_transitions_total` | custom_metrics.rs | Counter of credential lifecycle state transitions |
| `ethos_protocol_credential_lifecycle_errors_total` | custom_metrics.rs | Counter of failed lifecycle transitions |
| `ethos_protocol_contract_upgrade_events_total` | metrics.rs | Counter of on-chain `upgrade()` events observed |
| `ethos_protocol_http_request_duration_seconds` | custom_metrics.rs | Histogram of API latency |

### Scrape configuration and authentication

`/metrics` is **not** publicly accessible. The backend requires a bearer token
on every scrape request; unauthenticated requests receive `401 Unauthorized`
and no metric data. The token is read from the `METRICS_AUTH_TOKEN`
environment variable (if it is unset, the endpoint rejects all requests rather
than falling back to open access). Prometheus sends the token only over HTTPS
and verifies the scrape server's certificate.

- Endpoint: `GET /metrics` on the HTTPS ingress/proxy configured by
  `BACKEND_HOST` and `BACKEND_PORT`.
- Required header: `Authorization: Bearer <METRICS_AUTH_TOKEN>`.
- The token should be a long random value (e.g. `openssl rand -hex 32`) and
  shared only with the Prometheus instance that scrapes it.

The backend listener itself serves HTTP on port `3000`; it does not terminate
TLS. Point Prometheus at an HTTPS ingress or reverse proxy that routes `/metrics`
to the backend and forwards the `Authorization` header unchanged. Keep the
proxy-to-backend connection on a trusted, restricted internal network. Do not
point the HTTPS scrape target directly at the backend's plain-HTTP listener.

`monitoring/prometheus.yml` sets `scheme: https` and
`tls_config.insecure_skip_verify: false`; certificate verification is enabled.
The certificate must be valid for `BACKEND_HOST` and chain to a CA trusted by
Prometheus. If the ingress uses a private CA, add its mounted CA certificate as
`tls_config.ca_file` (for example `/etc/prometheus/certs/backend-ca.crt`). Never
set `insecure_skip_verify: true`.

`credentials_file` should contain the same value as `METRICS_AUTH_TOKEN` and
be readable only by the Prometheus user (for example, `chmod 600`). Mount it at
`/etc/prometheus/secrets/metrics_token` in the Prometheus environment. Avoid
putting the token inline in the configuration file or source control.

To start local collection:

```bash
export BACKEND_HOST=metrics.example.internal
export BACKEND_PORT=443
export DEPLOY_ENV=production
export METRICS_AUTH_TOKEN="$(openssl rand -hex 32)"
sudo install -d -o prometheus -g prometheus -m 700 /etc/prometheus/secrets
printf '%s' "$METRICS_AUTH_TOKEN" | sudo -u prometheus sh -c 'umask 077; cat > /etc/prometheus/secrets/metrics_token'
sudo -u prometheus env BACKEND_HOST="$BACKEND_HOST" BACKEND_PORT="$BACKEND_PORT" \
  DEPLOY_ENV="$DEPLOY_ENV" prometheus \
  --config.file=monitoring/prometheus.yml --config.expand-env
```

Set `BACKEND_HOST`, `BACKEND_PORT`, and `DEPLOY_ENV` in Prometheus's environment.
The config uses Prometheus's `--config.expand-env` flag to expand these values.
The backend must be started with the same `METRICS_AUTH_TOKEN` value.

To verify the endpoint is protected:

```bash
# Unauthenticated scrape must be rejected
curl -i "https://${BACKEND_HOST}:${BACKEND_PORT}/metrics" # -> 401 Unauthorized

# Authenticated scrape returns Prometheus text exposition
curl -H "Authorization: Bearer $METRICS_AUTH_TOKEN" \
  "https://${BACKEND_HOST}:${BACKEND_PORT}/metrics"
```

## 2. Grafana dashboards

Import the following dashboards (Grafana > Dashboards > Import > Upload JSON):

- `monitoring/grafana-dashboard-vault-activity.json` — vault creation rate,
  active vault count, check-in and release rates, contract paused state.
- `monitoring/grafana-dashboard-credential-lifecycle.json` — credential
  lifecycle transition/error rates, HTTP error rate, and API latency
  percentiles (p50/p95/p99), covering the "error trends" requirement.

Point the Grafana datasource at the same Prometheus instance configured in
step 1.

## 3. Alerting rules

`monitoring/alert_rules.yml` defines the following alerts, loaded by
Prometheus via `rule_files` and routed through Alertmanager:

- `EthosApiDown` — API has not been scraped successfully for 1 minute.
- `EthosHighErrorRate` — API error rate above 5% for 5 minutes.
- `EthosHighApiLatencyP99` — p99 API latency above 2s for 5 minutes.
- `EthosContractPaused` — the `ttl_vault` contract has been paused for 1 minute.
- `EthosContractUpgradeInProgress` — an `upgrade()` event was observed
  on-chain in the last 10 minutes.
- `EthosCredentialLifecycleAnomalies` — more than 10 credential lifecycle
  transition errors in 15 minutes.

Each alert's `annotations.runbook` links to the matching section of
[`docs/runbook-alerts.md`](./runbook-alerts.md).

## 4. Wiring an Alertmanager

Point Prometheus at an Alertmanager instance (see the `alerting:` block in
`monitoring/prometheus.yml`) and configure receivers (Slack/PagerDuty/email)
per your organization's on-call tooling. This guide does not prescribe a
specific receiver so it stays portable across environments.

## 5. Runbook

See [`docs/runbook-alerts.md`](./runbook-alerts.md) for the step-by-step
response for each alert above.
