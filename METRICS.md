# Metrics

## Market metrics (`/probe`)

| Metric                                | Type  | Labels                                      | Description                         |
|---------------------------------------|-------|---------------------------------------------|-------------------------------------|
| `polymarket_market_spread_bid`        | gauge | question, outcome, token_id, market_slug    | Bid price closest to the spread     |
| `polymarket_market_spread_ask`        | gauge | question, outcome, token_id, market_slug    | Ask price closest to the spread     |
| `polymarket_market_spread`            | gauge | question, outcome, token_id, market_slug    | Bid-ask spread                      |
| `polymarket_market_last_trade_price`  | gauge | question, outcome, token_id, market_slug    | Last trade price                    |
| `polymarket_market_tick_size`         | gauge | question, outcome, token_id, market_slug    | Minimum tick size                   |
| `polymarket_market_min_order_size`    | gauge | question, outcome, token_id, market_slug    | Minimum order size                  |
| `polymarket_market_fee_rate_bps`      | gauge | question, outcome, token_id, market_slug    | Fee rate in basis points            |
| `polymarket_market_open_interest`     | gauge | question, condition_id, market_slug         | Open interest value                 |
| `polymarket_market_top_holder_amount` | gauge | question, outcome, holder_name, holder_rank | Top holder position amount (top 20) |

## Wallet metrics (`/probe?module=wallet`)

| Metric                                                     | Type  | Labels                                                          | Description                                                                                           |
|------------------------------------------------------------|-------|-----------------------------------------------------------------|-------------------------------------------------------------------------------------------------------|
| `polymarket_wallet_position_shares`                        | gauge | wallet, condition_id, token_id, question, outcome, market_slug  | Open position shares                                                                                  |
| `polymarket_wallet_position_average_price`                 | gauge | wallet, condition_id, token_id, question, outcome, market_slug  | Average price paid per share in USDC                                                                  |
| `polymarket_wallet_position_current_price`                 | gauge | wallet, condition_id, token_id, question, outcome, market_slug  | Current price per share in USDC                                                                       |
| `polymarket_wallet_position_traded_usdc`                   | gauge | wallet, condition_id, token_id, question, outcome, market_slug  | USDC paid for the current open position                                                               |
| `polymarket_wallet_position_payout_if_win_usdc`            | gauge | wallet, condition_id, token_id, question, outcome, market_slug  | USDC paid if the current shares win                                                                   |
| `polymarket_wallet_position_current_value_usdc`            | gauge | wallet, condition_id, token_id, question, outcome, market_slug  | Current position value in USDC                                                                        |
| `polymarket_wallet_position_unrealized_gain_usdc`          | gauge | wallet, condition_id, token_id, question, outcome, market_slug  | Current value minus traded amount                                                                     |
| `polymarket_wallet_position_unrealized_gain_ratio`         | gauge | wallet, condition_id, token_id, question, outcome, market_slug  | Unrealized gain relative to traded amount                                                             |
| `polymarket_wallet_position_cash_pnl_usdc`                 | gauge | wallet, condition_id, token_id, question, outcome, market_slug  | Cash profit or loss in USDC reported by Polymarket                                                    |
| `polymarket_wallet_position_pnl_ratio`                     | gauge | wallet, condition_id, token_id, question, outcome, market_slug  | Profit or loss relative to initial value (0.10 = 10%)                                                 |
| `polymarket_wallet_position_realized_pnl_usdc`             | gauge | wallet, condition_id, token_id, question, outcome, market_slug  | Realized profit or loss in USDC                                                                       |
| `polymarket_wallet_position_spread`                        | gauge | wallet, condition_id, token_id, question, outcome, market_slug  | Bid-ask spread of the position's market outcome; missing when one side of the book is empty           |
| `polymarket_wallet_position_tick_size`                     | gauge | wallet, condition_id, token_id, question, outcome, market_slug  | Minimum tick size of the position's market outcome                                                    |
| `polymarket_wallet_all_time_realized_pnl_usdc`             | gauge | wallet                                                          | All-time realized profit or loss, including closed position history                                   |
| `polymarket_wallet_pnl_snapshot_complete`                  | gauge | wallet                                                          | 1 after the complete open and closed books have been read successfully, including an empty wallet     |
| `polymarket_wallet_market_pnl_usdc`                        | gauge | wallet, event_id, event_slug, condition_id, question, component | Cumulative market P&L; component is `realized`, `unrealized`, or `total`                              |
| `polymarket_wallet_market_first_entry_timestamp_seconds`   | gauge | wallet, event_id, event_slug, condition_id, question            | Earliest acquisition in the market; 0 when unknown                                                    |
| `polymarket_wallet_market_status`                          | gauge | wallet, event_id, event_slug, condition_id, question            | 0 = closed, 1 = redeemable, 2 = open; the most active remaining position determines the market status |
| `polymarket_wallet_market_last_activity_timestamp_seconds` | gauge | wallet, event_id, event_slug, condition_id, question            | Latest trade or position activity in the market; 0 when unknown                                       |

## Exporter health metrics (`/metrics`)

| Metric                                    | Type  | Description                              |
|-------------------------------------------|-------|------------------------------------------|
| `polymarket_exporter_active_slugs`        | gauge | Number of actively tracked slugs         |
| `polymarket_exporter_websocket_connected` | gauge | Whether the WebSocket is connected (1/0) |
