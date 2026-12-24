# Polymarket Exporter

Prometheus exporter for [Polymarket](https://polymarket.com) markets and wallets. Listens on `:9184`.

## Quick start

Full stack (Prometheus + Grafana + Alertmanager) in [`example/`](example/README.md):

```bash
cd example
docker compose pull polymarket-exporter
docker compose up -d
./backfill.sh --address <wallet-address>
```

### Market dashboard

![grafana-market-dashboard](image/grafana-market-dashboard.png)

### Wallet dashboard

![grafana-wallet-dashboard](image/grafana-wallet-dashboard.png)

## Run standalone

```bash
docker run -p 9184:9184 ghcr.io/prophet-spaces/polymarket-exporter:latest
```

Or use a binary from [Releases](https://github.com/prophet-spaces/polymarket-exporter/releases), or build with `cargo build --release`.

```
polymarket-exporter [OPTIONS]
  -c, --config <PATH>   Config file [default: config.toml] [env: CONFIG_PATH]
  -l, --listen <ADDR>   Listen address [env: LISTEN_ADDR]
```

Config is optional; see [`config.toml.example`](config.toml.example). Log level: `RUST_LOG` (default `polymarket_exporter=info,warn`).

## Endpoints

| Endpoint                                    | Description                    |
|---------------------------------------------|--------------------------------|
| `GET /probe?target=<slug>`                  | Market metrics                 |
| `GET /probe?module=wallet&target=<address>` | Wallet positions and P&L       |
| `GET /metrics`                              | Exporter health                |

```bash
curl -s "http://127.0.0.1:9184/probe?target=<slug>"
```

Scrape config example: [`example/prometheus/prometheus.yml`](example/prometheus/prometheus.yml). Metric list: [METRICS.md](METRICS.md).

## License

[GPL-2.0](LICENSE)
