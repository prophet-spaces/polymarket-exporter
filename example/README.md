# Polymarket Monitoring Stack

Full Prometheus + Grafana + Alertmanager stack for monitoring Polymarket prediction markets.

```
┌──────────┐    scrape     ┌─────────────────────┐    probe     ┌──────────────┐
│Prometheus├───────────────►│polymarket-exporter  ├────────────►│ Polymarket   │
│  :9090   │               │       :9184         │  (REST+WS)  │    APIs      │
└────┬─────┘               └─────────────────────┘             └──────────────┘
     │
     ├──── alerts ────►  Alertmanager :9093  ────►  Telegram Bot
     │
     └──── query  ────►  Grafana :3000
```

## Prerequisites

- Docker and Docker Compose

## Quick Start

```bash
cd example

# (Optional) Set up Telegram alerts — see below
cp .env.example .env
# Edit .env with your bot token and chat ID

docker compose pull polymarket-exporter
docker compose up -d
```

## Services

| Service              | URL                                |
|----------------------|------------------------------------|
| Grafana              | http://localhost:3000 (admin/admin) |
| Prometheus           | http://localhost:9090               |
| Alertmanager         | http://localhost:9093               |
| Polymarket Exporter  | http://localhost:9184               |

Grafana default login: `admin` / `admin`. Anonymous read access is enabled.

## Monitored Markets

The stack scrapes two example markets (configured in `prometheus/prometheus.yml`):

- `will-jesus-christ-return-before-2027`
- `will-china-invade-taiwan-by-december-31-2027`

To add more markets, append slugs to the `targets` list:

```yaml
static_configs:
  - targets:
      - will-jesus-christ-return-before-2027
      - will-china-invade-taiwan-by-december-31-2027
      - your-new-slug-here
```

## Monitored Wallet

The example scrapes one wallet every five minutes. Replace the zero address in
`prometheus/prometheus.yml` with your own `0x` address before using it:

```yaml
  - job_name: polymarket-wallet
    static_configs:
      - targets:
          - 0xyour-wallet-address
```

## Backfill Wallet History

Prometheus only knows what it scraped. To fill time before the stack started, or a long
downtime, rebuild the per-market P&L and per-position history (`polymarket_wallet_position_*`)
from the wallet's on-chain activity and import it:

```bash
./backfill.sh --address 0xyour-wallet-address
```

It needs only `bash`, `curl`, `jq` and `docker`; `promtool` runs inside the Prometheus image.

| Option            | Default                                                           | Meaning                                                               |
|-------------------|-------------------------------------------------------------------|-----------------------------------------------------------------------|
| `--address`       | required, repeat for more wallets                                 | Wallet to backfill                                                    |
| `--step`          | `1h`                                                              | Time between points; a range start between points uses the next point |
| `--from` / `--to` | first on-chain transaction, or the retention limit if later / now | Time range, as `YYYY-MM-DD` or `YYYY-MM-DDTHH:MM:SSZ`                 |
| `--prometheus`    | `http://localhost:9090`                                           | Prometheus to read retention and existing samples from                |
| `--dry-run`       | off                                                               | Write the OpenMetrics file and stop                                   |
| `--force`         | off                                                               | Import even when the comparison check fails                           |

The script values each market from trades, redeems and Polymarket price history, compares
the result with samples Prometheus already has (it stops if they differ by more than $1
plus one price tick), imports the blocks with `promtool`, and restarts Prometheus so it loads
them. Markets with on-chain events it cannot replay are skipped and listed. Gaps inside a
selected range do not need a backfill for the P&L panels: only the range start does.

Position metrics (shares, prices, value, gains) are only written at points where Prometheus has
no live wallet sample in the previous 10 minutes, so they fill gaps without mixing with scraped
data. `polymarket_wallet_all_time_realized_pnl_usdc` is not rebuilt, because Polymarket's
figure cannot be reproduced from activity alone.

Prometheus deletes samples older than its retention (`--storage.tsdb.retention.time`, `10y`
in this stack), and the backfill starts no earlier than that limit.

## Telegram Alerts Setup

1. Create a bot via [@BotFather](https://t.me/BotFather) on Telegram — save the bot token.
2. Get your chat ID by messaging [@userinfobot](https://t.me/userinfobot) or adding the bot to a group.
3. Create a `.env` file:

```env
TELEGRAM_BOT_TOKEN=123456789:ABCdefGhIjKlMnOpQrStUvWxYz
TELEGRAM_CHAT_ID=-1001234567890
```

4. Restart the stack: `docker compose up -d`

## Alert Rules

All polymarket metrics are **gauges** (not counters), so `rate()` cannot be used.
The rules use gauge-appropriate PromQL functions:

| Alert                             | Function    | Expression                                                            | Why                                           |
|-----------------------------------|-------------|-----------------------------------------------------------------------|-----------------------------------------------|
| MarketLargePriceMovement          | `delta()`   | `abs(delta(polymarket_market_last_trade_price[15m])) > 0.05`          | Catches sudden price jumps/drops              |
| MarketWideSpread                  | (direct)    | `(polymarket_market_spread / polymarket_market_tick_size) > 2` for 5m | Detects illiquid conditions (tick-normalised) |
| MarketLargeOpenInterestChange     | `delta()`   | `abs(delta(polymarket_market_open_interest[15m])) > 100000`           | Detects large money flows                     |
| MarketHighVolatility              | `changes()` | `changes(polymarket_market_last_trade_price[5m]) > 20` for 2m         | Detects unusually frequent price changes      |
| MarketSustainedPriceDrift         | `deriv()`   | `abs(deriv(polymarket_market_last_trade_price[10m])) > 0.001` for 5m  | Detects steady directional movement           |
| WalletLargePositionPriceMovement  | `delta()`   | `abs(delta(polymarket_wallet_position_current_price[15m])) > 0.05`    | Catches material position price moves         |
| WalletLargePositionCashLoss       | `delta()`   | `-delta(polymarket_wallet_position_cash_pnl_usdc[5m]) > 100`         | Catches a cash loss above 100 USDC in 5m      |
| WalletLargePositionPercentageLoss | `delta()`   | `-delta(polymarket_wallet_position_pnl_ratio[5m]) * 100 > 10`        | Catches a P&L drop above 10 points in 5m      |
| WalletProbeFailing                | `up`        | `up{job="polymarket-wallet"} == 0` for 2m                             | Wallet scrape health check                    |
| ExporterMarketProbeFailing        | `up`        | `up{job="polymarket-market"} == 0` for 2m                             | Market-probe health check                     |
| ExporterWebSocketDisconnected     | (direct)    | `websocket_connected == 0` for 5m                                     | Real-time feed health check                   |

## Test Alertmanager

Test you can get message

```bash
curl -X POST -H "Content-Type: application/json" \
-d '[{
  "labels": {
    "alertname": "TestAlert",
    "severity": "critical",
    "instance": "localhost"
  },
  "annotations": {
    "summary": "This is a manual test alert",
    "description": "Testing Alertmanager connectivity and receivers."
  }
}]' \
http://localhost:9093/api/v2/alerts
```
