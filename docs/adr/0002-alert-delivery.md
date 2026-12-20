# ADR 0002: Alert delivery in the lab, and how it becomes Telegram or Slack

Status: accepted.

## Context
The roadmap asks for Alertmanager to deliver to Telegram or Slack. Both need a secret (a bot token or a webhook URL) that belongs to the person
running the lab and must never be committed. A lab that only works after pasting a secret into a file is hard to run, and impossible to test in CI.

## Decision
- In the lab Alertmanager delivers to **webhooks of an in-cluster receiver** (`alert-sink`, in `app/obsdemo/alertsink.py`), one path per receiver
  (`/page`, `/ticket`, `/watchdog`, `/unrouted`). The sink records each notification, so tests can assert **what was routed where** and that a
  runbook link was attached. This is what makes the failure drills and `make trigger-*` assertions possible.
- Routing is spelled out in `deploy/values/kube-prometheus-stack.yaml` and tested by `make routing-test` (amtool), including the cases that must
  *not* page: no severity, and a typo in the severity. Those land in `unrouted`, which is noisy on purpose.
- The `Watchdog` alert always fires and goes to its own receiver. In production an **external** service (Healthchecks.io, a cloud heartbeat) watches
  for it to stop, because Alertmanager cannot report that Alertmanager is down.

## Going to Telegram or Slack
Nothing in the routing changes; only the receiver body does, and the secret comes from a Kubernetes Secret, not from Git:

```yaml
# kubectl -n monitoring create secret generic alert-secrets --from-literal=telegram-token=...   (never commit it)
alertmanager:
  alertmanagerSpec:
    secrets: [alert-secrets]            # mounted at /etc/alertmanager/secrets/alert-secrets/
  config:
    receivers:
      - name: page
        telegram_configs:
          - bot_token_file: /etc/alertmanager/secrets/alert-secrets/telegram-token
            chat_id: -1001234567890
            parse_mode: HTML
            message: '{{ .CommonLabels.alertname }}: {{ .CommonAnnotations.summary }}  {{ .CommonAnnotations.runbook_url }}'
```
For Slack use `slack_configs` with `api_url_file`. This was **not run**: it needs a real token. The webhook path is what the tests exercise.

## Consequences
- The lab runs and is tested end to end with no external account.
- The real-receiver config is untested here, so the first delivery to a real chat needs a manual check.
