#!/usr/bin/env bash
set -euo pipefail

API=https://data-api.polymarket.com/v2
JOB=polymarket-wallet
PROMETHEUS=http://localhost:9090
STEP=1h
FROM=
TO=
DRY_RUN=
FORCE=
ADDRESSES=()
HERE=$(cd "$(dirname "$0")" && pwd)

usage() {
  echo "usage: $0 --address 0x... [--address 0x...] [--step 1h] [--from DATE] [--to DATE] [--prometheus URL] [--dry-run] [--force]" >&2
  exit 2
}
die() { echo "error: $*" >&2; exit 1; }

while [ $# -gt 0 ]; do
  case $1 in
    --address) ADDRESSES+=("${2:?}"); shift 2 ;;
    --step) STEP=${2:?}; shift 2 ;;
    --from) FROM=${2:?}; shift 2 ;;
    --to) TO=${2:?}; shift 2 ;;
    --prometheus) PROMETHEUS=${2:?}; shift 2 ;;
    --dry-run) DRY_RUN=1; shift ;;
    --force) FORCE=1; shift ;;
    *) usage ;;
  esac
done
[ ${#ADDRESSES[@]} -gt 0 ] || usage

seconds() {
  local n=${1%?} unit=${1: -1}
  case $n in ''|*[!0-9]*) die "bad duration: $1" ;; esac
  case $unit in
    s) echo "$n" ;;
    m) echo $((n * 60)) ;;
    h) echo $((n * 3600)) ;;
    d) echo $((n * 86400)) ;;
    w) echo $((n * 604800)) ;;
    y) echo $((n * 31536000)) ;;
    *) die "bad duration: $1" ;;
  esac
}
epoch() {
  jq -rn --arg d "$1" '$d | sub("Z$"; "") | (if test("T") then . else . + "T00:00:00" end) + "Z" | fromdateiso8601' 2>/dev/null || die "bad date: $1"
}
iso() { jq -rn --argjson t "$1" '$t | todate'; }
fetch() { curl -fsS --compressed -A polymarket-exporter-backfill "$@"; }
prom() {
  if [ $# -gt 1 ]; then fetch -G "$PROMETHEUS/api/v1/query" --data-urlencode "query=$1" --data-urlencode "time=$2"
  else fetch -G "$PROMETHEUS/api/v1/query" --data-urlencode "query=$1"; fi
}
api_pages() {
  local path=$1 cursor= page anchor
  shift
  anchor=$1
  while :; do
    local args=()
    if [ -n "$cursor" ]; then
      args=(--data-urlencode "$anchor" --data-urlencode "cursor=$cursor")
    else
      for param in "$@"; do args+=(--data-urlencode "$param"); done
    fi
    page=$(fetch -G "$API/$path" "${args[@]}")
    printf '%s' "$page" | jq -c '.data[]'
    cursor=$(printf '%s' "$page" | jq -r '.pagination.next_cursor // empty')
    [ -n "$cursor" ] || break
  done
}

STEP_SECONDS=$(seconds "$STEP")
[ "$STEP_SECONDS" -ge 300 ] || die "--step must be at least 5m"
NOW=$(date +%s)
WORK=$(mktemp -d "${TMPDIR:-/tmp}/polymarket-backfill.XXXXXX")
[ -n "$DRY_RUN" ] || trap 'rm -rf -- "$WORK"' EXIT

LIB=$(cat <<'JQ'
def grid: [range(($from / $step | ceil) * $step; $to + 1; $step)];
def events:
  (map(select(.token_id != "")) | map({key: "\(.condition_id)/\(.outcome)", value: .token_id}) | from_entries) as $tok
  | [.[] | select(.condition_id != "" and (.type | IN("TRADE", "REDEEM")))
      | {time: .timestamp, token: (if .token_id != "" then .token_id else $tok["\(.condition_id)/\(.outcome)"] end),
         market: .condition_id, buy: (.type == "TRADE" and .side == "BUY"), size, usdc: .usdc_size}
      | select(.token != null)];
def delta: if .buy then .size else -.size end;
JQ
)

HELD=$(cat <<'JQ'
($act | events) as $ev | ($ev | length) as $n
| reduce grid[] as $t ({i: 0, shares: {}, held: {}};
    until(.i >= $n or $ev[.i].time >= $t; .shares[$ev[.i].token] += ($ev[.i] | delta) | .i += 1)
    | reduce (.shares | to_entries[] | select(.value > 0.1) | .key) as $k (.; .held[$k] |= {first: (.first // $t), last: $t}))
| .held | to_entries[] | "\(.key) \(.value.first) \(.value.last)"
JQ
)

PRICES=$(cat <<'JQ'
# Polymarket stops price history when a market resolves; a history ending a day before the fetch end is settled.
sort_by(.timestamp) as $trades
| if ($trades | length) == 0 then empty else
    {($token): {times: [$trades[].timestamp], values: [$trades[].price],
                settled: ($trades[-1].timestamp as $l | if $l < $end - 86400 then $l else 1e18 end)}}
  end
JQ
)

BUILD=$(cat <<'JQ'
($px[0]) as $prices
| ($cov | map({key: tostring, value: true}) | from_entries) as $covered
| def price($tok; $t):
    $prices[$tok] as $s
    | if $s == null then {price: 0, settled: false}
      else ($s.times | bsearch($t)) as $k
      | (if $k >= 0 then $k else -2 - $k end) as $j
      | {price: (if $j >= 0 then $s.values[$j] else 0 end), settled: ($t >= $s.settled)}
      end;
($act | events) as $ev | ($ev | length) as $n
| ([$act[] | select(.condition_id != "" and (.type | IN("TRADE", "REDEEM", "REWARD", "YIELD", "MAKER_REBATE", "TAKER_REBATE", "REFERRAL_REWARD", "DEPOSIT", "WITHDRAWAL") | not))
    | {key: .condition_id, value: "\(.type) activity is not supported"}] | from_entries) as $unsupported
| (reduce $ev[] as $e ({}; .[$e.token] += ($e | delta))) as $final
| ($pos | map(select(.status != "CLOSED")) | map({key: .token_id, value: .current_size}) | from_entries) as $current
| ($pos | map({key: .condition_id, value: true}) | from_entries) as $known
| (([$ev[] | select($known[.market] | not) | {key: .market, value: "market is missing from Polymarket positions"}]
    + [$ev[] | select(((($final[.token] // 0) - ($current[.token] // 0)) | fabs) > 0.01)
        | {key: .market, value: "replayed holdings differ from Polymarket positions"}]
    | from_entries) + $unsupported) as $skip
| ($skip | to_entries[] | {skipped: .key, reason: .value}),
  (foreach grid[] as $t ({i: 0, pos: {}, realized: {}, rtok: {}, last: {}};
      until(.i >= $n or $ev[.i].time >= $t;
        $ev[.i] as $e
        | (.pos[$e.token] // {shares: 0, cost: 0, market: $e.market}) as $p
        | if $e.buy then .pos[$e.token] = ($p | .shares += $e.size | .cost += $e.usdc)
          else (if $p.shares > 1e-9 then $p.cost / $p.shares else 0 end) as $avg
            | .realized[$e.market] += ($e.usdc - $avg * $e.size)
            | .rtok[$e.token] += ($e.usdc - $avg * $e.size)
            | .pos[$e.token] = ($p | .cost -= $avg * $e.size | .shares -= $e.size)
          end
        | .last[$e.market] = $e.time
        | .i += 1);
      . as $s
      | (reduce ($s.pos | to_entries[] | select(.value.shares > 1e-6)) as $kv ({};
          price($kv.key; $t) as $q
          | .[$kv.value.market].unrealized += ($kv.value.shares * $q.price - $kv.value.cost)
          | .[$kv.value.market].value += ($kv.value.shares * $q.price)
          | if $kv.value.shares > 0.1
            then .[$kv.value.market].status = ([.[$kv.value.market].status // 0, (if $q.settled then 1 else 2 end)] | max)
            else . end)) as $v
      | ($s.last | keys[] | select($skip[.] == null)
         | {m: ., t: $t, realized: ($s.realized[.] // 0), unrealized: ($v[.].unrealized // 0),
            value: ($v[.].value // 0), status: ($v[.].status // 0), activity: $s.last[.]}),
        (select($covered["\($t)"] | not)
         | ($s.pos | to_entries[] | select(.value.shares > 0.1 and $skip[.value.market] == null)
             | price(.key; $t) as $q | select($q.settled | not)
             | {p: .key, c: .value.market, t: $t, shares: .value.shares, cost: .value.cost,
                price: $q.price, realized: ($s.rtok[.key] // 0)}))))
JQ
)

CHECK=$(cat <<'JQ'
([inputs | select(.m)] | map({key: "\(.m)/\(.t)", value: .}) | from_entries) as $rows
| ($pos | map({key: .condition_id, value: .title}) | from_entries) as $title
| [$live[] | . as $l | $rows["\(.m)/\(.t)"] | select(. != null)
    | {d: ((.realized + .unrealized - $l.v) | fabs), value, rebuilt: (.realized + .unrealized), live: $l.v,
       question: $title[$l.m], t: $l.t}]
| {checked: length, failed: (map(select(.d > 1 + 0.001 * .value)) | length), worst: (max_by(.d) // null)}
JQ
)

RENDER=$(cat <<'JQ'
def esc: tostring | gsub("\\\\"; "\\\\\\\\") | gsub("\""; "\\\"") | gsub("\n"; "\\n");
def same($a; $b): $a.realized == $b.realized and $a.unrealized == $b.unrealized and $a.activity == $b.activity;
def trim: if .[-1].status != 0 then . else
    . as $r | (length | until(. <= 1 or (same($r[. - 1]; $r[. - 2]) | not); . - 1)) as $keep | $r[:$keep]
  end;
($pos | group_by(.condition_id)
  | map({key: .[0].condition_id, value: {event_id: .[0].event_id, event_slug: .[0].event_slug,
         question: .[0].title, slug: .[0].slug, first: (map(.first_entry_at) | min)}}) | from_entries) as $meta
| ($pos | map({key: .token_id, value: {question: .title, outcome: .outcome, slug: .slug}}) | from_entries) as $tmeta
| [inputs] as $rows
| ($rows | map(select(.m)) | group_by(.m) | map(trim)) as $groups
| ($rows | map(select(.p)) | group_by(.p)) as $tokens
| "instance=\"\($wallet | esc)\",job=\"\($job)\",wallet=\"\($wallet | esc)\"" as $wl
| ((["polymarket_wallet_market_pnl_usdc", "polymarket_wallet_market_first_entry_timestamp_seconds",
     "polymarket_wallet_market_status", "polymarket_wallet_market_last_activity_timestamp_seconds"] | to_entries[]) as {key: $k, value: $name}
   | "# TYPE \($name) gauge",
     ($groups[] | .[0].m as $m | $meta[$m] as $x
      | "event_id=\"\($x.event_id | esc)\",event_slug=\"\($x.event_slug | esc)\",instance=\"\($wallet | esc)\",job=\"\($job)\",question=\"\($x.question | esc)\",wallet=\"\($wallet | esc)\",condition_id=\"\($m | esc)\"" as $base
      | if $k == 0
        then ("realized", "unrealized", "total") as $c | .[]
          | "\($name){\($base),component=\"\($c)\"} \(if $c == "realized" then .realized elif $c == "unrealized" then .unrealized else .realized + .unrealized end) \(.t)"
        else .[] | "\($name){\($base)} \(if $k == 1 then $x.first elif $k == 2 then .status else .activity end) \(.t)"
        end)),
  (("shares", "average_price", "current_price", "traded_usdc", "payout_if_win_usdc", "current_value_usdc",
    "unrealized_gain_usdc", "unrealized_gain_ratio", "cash_pnl_usdc", "pnl_ratio", "realized_pnl_usdc") as $f
   | "polymarket_wallet_position_\($f)" as $name
   | "# TYPE \($name) gauge",
     ($tokens[] | .[0] as $r | ($tmeta[$r.p] // {question: ($meta[$r.c].question // ""), outcome: "", slug: $meta[$r.c].slug}) as $x
      | "\($wl),condition_id=\"\($r.c | esc)\",token_id=\"\($r.p | esc)\",question=\"\($x.question | esc)\",outcome=\"\($x.outcome | esc)\"\(
          if ($x.slug // "") == "" then "" else ",market_slug=\"\($x.slug | esc)\"" end)" as $base
      | .[] | (.shares * .price) as $value | ($value - .cost) as $gain
      | "\($name){\($base)} \(if $f == "shares" or $f == "payout_if_win_usdc" then .shares
          elif $f == "average_price" then (if .shares > 0 then .cost / .shares else 0 end)
          elif $f == "current_price" then .price
          elif $f == "traded_usdc" then .cost
          elif $f == "current_value_usdc" then $value
          elif $f == "unrealized_gain_usdc" or $f == "cash_pnl_usdc" then $gain
          elif $f == "unrealized_gain_ratio" then (if .cost == 0 then "NaN" else $gain / .cost end)
          elif $f == "pnl_ratio" then (if .cost == 0 then 0 else $gain / .cost end)
          else .realized end) \(.t)")),
  "# EOF"
JQ
)

backfill() {
  local address=$1 dir instance first from to retention grid0 last count every
  dir=$WORK/$address
  mkdir -p "$dir"
  instance=$(prom "group by (instance) (up{job=\"$JOB\"})" \
    | jq -r --arg a "$address" '.data.result[].metric.instance | select(ascii_downcase == ($a | ascii_downcase))' | head -n 1)
  if [ -z "$instance" ]; then
    echo "  $address is not a \"$JOB\" target in Prometheus; using it as written" >&2
    instance=$address
  fi

  api_pages activity "user=$address" start=1 limit=1000 sort_direction=ASC > "$dir/activity.jsonl"
  if [ ! -s "$dir/activity.jsonl" ]; then echo "  no on-chain activity, nothing to backfill"; return; fi
  first=$(head -n 1 "$dir/activity.jsonl" | jq .timestamp)
  if [ -n "$FROM" ]; then
    from=$(epoch "$FROM")
  else
    from=$first
    retention=$(fetch "$PROMETHEUS/api/v1/status/flags" | jq -r '.data["storage.tsdb.retention.time"] // "0s"')
    if [ "$retention" != 0s ]; then
      retention=$((NOW - $(seconds "$retention") + STEP_SECONDS))
      [ "$retention" -le "$from" ] || from=$retention
    fi
  fi
  if [ -n "$TO" ]; then to=$(epoch "$TO"); else to=$NOW; fi
  grid0=$(( (from + STEP_SECONDS - 1) / STEP_SECONDS * STEP_SECONDS ))
  if [ "$grid0" -gt "$to" ]; then echo "  time range is shorter than one step, nothing to backfill"; return; fi
  last=$(( grid0 + (to - grid0) / STEP_SECONDS * STEP_SECONDS ))
  echo "  first on-chain transaction $(iso "$first")"
  echo "  backfilling $(iso "$grid0") to $(iso "$last") every $STEP"

  api_pages positions "user=$address" status=OPEN filter_type=TOKENS filter_amount=0 limit=1000 include_archived=true > "$dir/positions.jsonl"
  api_pages positions "user=$address" status=CLOSED filter_type=TOKENS filter_amount=0 limit=1000 >> "$dir/positions.jsonl"

  local vars=(--argjson from "$grid0" --argjson to "$last" --argjson step "$STEP_SECONDS")
  jq -n -r "${vars[@]}" --slurpfile act "$dir/activity.jsonl" "$LIB $HELD" > "$dir/held.txt"

  local token start end bucket file held_from held_to
  echo "  fetching price history for $(wc -l < "$dir/held.txt" | tr -d ' ') held tokens"
  while read -r token held_from held_to <&3; do
    file=$dir/p_$token.jsonl
    : > "$file"
    start=$((held_from - STEP_SECONDS))
    while [ "$start" -le "$held_to" ]; do
      end=$((start + 1209600))
      [ "$end" -le $((held_to + 1)) ] || end=$((held_to + 1))
      for bucket in 300 1800 10800; do
        api_pages prices-history "token_id=$token" "start=$start" "end=$end" "bucket_seconds=$bucket" > "$dir/window.jsonl"
        if [ -s "$dir/window.jsonl" ]; then cat "$dir/window.jsonl" >> "$file"; break; fi
      done
      start=$((start + 1209600))
    done
  done 3< "$dir/held.txt"
  while read -r token held_from held_to <&3; do
    file=$dir/p_$token.jsonl
    [ -s "$file" ] || continue
    jq -s --arg token "$token" --argjson end $((held_to + 1)) "$PRICES" "$file"
  done 3< "$dir/held.txt" | jq -s 'add // {}' > "$dir/prices.json"

  # Grid points where Prometheus already has live wallet-probe samples; position metrics are only filled elsewhere.
  : > "$dir/covered.jsonl"
  local live_query="max(last_over_time(polymarket_wallet_pnl_snapshot_complete{job=\"$JOB\",instance=\"$instance\"}[10m]))
    or max(last_over_time(polymarket_wallet_all_time_realized_pnl_usdc{job=\"$JOB\",instance=\"$instance\"}[10m]))"
  start=$grid0
  while [ "$start" -le "$last" ]; do
    end=$((start + 10000 * STEP_SECONDS))
    [ "$end" -le "$last" ] || end=$last
    fetch -G "$PROMETHEUS/api/v1/query_range" --data-urlencode "query=$live_query" \
      --data-urlencode "start=$start" --data-urlencode "end=$end" --data-urlencode "step=$STEP_SECONDS" \
      | jq -c '.data.result[].values[][0] | floor' >> "$dir/covered.jsonl"
    start=$((end + STEP_SECONDS))
  done

  jq -n -c "${vars[@]}" --slurpfile act "$dir/activity.jsonl" --slurpfile pos "$dir/positions.jsonl" \
    --slurpfile px "$dir/prices.json" --slurpfile cov "$dir/covered.jsonl" "$LIB $BUILD" > "$dir/rows.jsonl"

  count=$(( (last - grid0) / STEP_SECONDS + 1 ))
  every=$(( count / 8 ))
  [ "$every" -ge 1 ] || every=1
  : > "$dir/live.jsonl"
  local k t
  for ((k = 0; k < count; k += every)); do
    t=$((grid0 + k * STEP_SECONDS))
    prom "last_over_time(polymarket_wallet_market_pnl_usdc{job=\"$JOB\",instance=\"$instance\",component=\"total\"}[10m])" "$t" \
      | jq -c --argjson t "$t" '.data.result[] | {t: $t, m: .metric.condition_id, v: (.value[1] | tonumber)}' >> "$dir/live.jsonl"
  done
  jq -n --slurpfile live "$dir/live.jsonl" --slurpfile pos "$dir/positions.jsonl" "$CHECK" "$dir/rows.jsonl" > "$dir/check.json"
  jq -r '
    if .checked == 0 then "  no samples in Prometheus to compare with"
    else "  compared \(.checked) values with samples already in Prometheus: \(.failed) beyond $1 + one price tick; largest difference $\(.worst.d * 100 | round / 100)"
      + " (\(.worst.question) at \(.worst.t | todate): rebuilt \(.worst.rebuilt * 100 | round / 100), Prometheus \(.worst.live * 100 | round / 100))"
    end' "$dir/check.json"
  jq -r --slurpfile pos "$dir/positions.jsonl" '
    ($pos | map({key: .condition_id, value: .title}) | from_entries) as $title
    | select(.skipped) | "  skipped \($title[.skipped] // .skipped): \(.reason)"' "$dir/rows.jsonl" >&2
  if [ "$(jq .failed "$dir/check.json")" -gt 0 ] && [ -z "$FORCE" ]; then
    die "backfill differs from Prometheus by more than \$1 plus one price tick; rerun with --force to import anyway"
  fi

  jq -n -r --arg wallet "$instance" --arg job "$JOB" --slurpfile pos "$dir/positions.jsonl" "$RENDER" "$dir/rows.jsonl" > "$dir/backfill.om"
  echo "  $(jq -s '[.[] | select(.m) | .m] | unique | length' "$dir/rows.jsonl") markets, $(jq -s '[.[] | select(.p) | .p] | unique | length' "$dir/rows.jsonl") positions ($(wc -l < "$dir/covered.jsonl" | tr -d ' ') of $count points already live), $(grep -vc '^#' "$dir/backfill.om") samples, $(( $(wc -c < "$dir/backfill.om") / 1000000 )) MB"

  if [ -n "$DRY_RUN" ]; then echo "  dry run: wrote $dir/backfill.om"; return; fi
  (cd "$HERE" && docker compose run --rm --no-deps -v "$dir/backfill.om:/backfill.om:ro" --entrypoint sh prometheus -c \
    'rm -rf /prometheus/backfill && promtool tsdb create-blocks-from openmetrics --max-block-duration=24h /backfill.om /prometheus/backfill >/dev/null && mkdir -p /prometheus/data && mv /prometheus/backfill/* /prometheus/data/ && rmdir /prometheus/backfill')
  echo "  imported"
}

for address in "${ADDRESSES[@]}"; do
  echo "$address"
  backfill "$address"
done
[ -n "$DRY_RUN" ] || (cd "$HERE" && docker compose restart prometheus)
