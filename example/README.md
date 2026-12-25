# Polymarket Monitoring Stack

Prometheus + Grafana + Alertmanager with polymarket-exporter. Alerts go to Telegram.

## Quick start

```bash
cp .env.example .env
docker compose pull polymarket-exporter
docker compose up -d
```

For Telegram alerts, set `TELEGRAM_BOT_TOKEN` (from [@BotFather](https://t.me/BotFather)) and `TELEGRAM_CHAT_ID` (from [@userinfobot](https://t.me/userinfobot)) in `.env`, then run `docker compose up -d` again.

| Service      | URL                                  |
|--------------|--------------------------------------|
| Grafana      | http://localhost:3000 (admin/admin)  |
| Prometheus   | http://localhost:9090                |
| Alertmanager | http://localhost:9093                |
| Exporter     | http://localhost:9184                |

## Configure

- Markets and wallets to scrape: `targets` in [`prometheus/prometheus.yml`](prometheus/prometheus.yml).
- Alert rules: [`prometheus/alert_rules.yml`](prometheus/alert_rules.yml).
- Watchdog: an alert that always fires and is sent to Telegram every hour, so silence means alerting is broken. Set `WATCHDOG_ENABLED=false` in `.env` to turn it off.

## Backfill wallet history

Fills wallet P&L and position history from before Prometheus started scraping. Needs `bash`, `curl`, `jq` and `docker`.

```bash
./backfill.sh --address 0x<wallet-address>
```

| Option            | Default                               | Meaning                                  |
|-------------------|---------------------------------------|------------------------------------------|
| `--address`       | required, repeat for more wallets     | Wallet to backfill                       |
| `--step`          | `1h`                                  | Time between points                      |
| `--from` / `--to` | first transaction / now               | `YYYY-MM-DD` or `YYYY-MM-DDTHH:MM:SSZ`   |
| `--prometheus`    | `http://localhost:9090`               | Prometheus to compare and import into    |
| `--dry-run`       | off                                   | Write the OpenMetrics file and stop      |
| `--force`         | off                                   | Import even when the comparison fails    |

## Test alerts

```bash
curl -X POST -H "Content-Type: application/json" \
  -d '[{"labels":{"alertname":"TestAlert","severity":"critical"}}]' \
  http://localhost:9093/api/v2/alerts
```
