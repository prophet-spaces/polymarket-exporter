import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const dashboard = JSON.parse(readFileSync(new URL('./dashboards/wallet.json', import.meta.url)));
const exprs = id => dashboard.panels.find(panel => panel.id === id).targets.map(target => target.expr);
const resolve = (expr, result = '>= -Inf') => expr
  .replaceAll('${__from:date:seconds}', '600')
  .replaceAll('${__to:date:seconds}', '1200')
  .replaceAll('${__range_s}', '600')
  .replaceAll('$wallet', 'test-wallet')
  .replaceAll('${result:raw}', result);
const [table] = exprs(105);
const [walletPnl] = exprs(106).map(expr => resolve(expr));
const [dataFrom, dataTo] = exprs(107).map(expr => resolve(expr));
const query = result => resolve(table, result);
for (const expr of [query(), walletPnl, dataFrom, dataTo]) assert(!expr.includes('$'), 'unresolved dashboard variable');
assert.equal(dashboard.panels.length, 9);
assert.deepEqual(dashboard.templating.list.map(variable => variable.name), ['wallet', 'result']);

const scope = 'job="polymarket-wallet",instance="test-wallet",wallet="test-wallet"';
const labels = (id, market = id) => `${scope},event_id="${id}",event_slug="event-${id}",condition_id="0x${market}",question="Question ${market}"`;
const series = (name, labels, values) => ({ series: `${name}{${labels}}`, values });
function event(id, realized, unrealized, total, first = '100+0x4', status = '2 2 2 2 0', activity = '100+0x4', market = id) {
  return [
    ...Object.entries({ realized, unrealized, total }).map(([component, values]) =>
      series('polymarket_wallet_market_pnl_usdc', `${labels(id, market)},component="${component}"`, values)),
    series('polymarket_wallet_market_first_entry_timestamp_seconds', labels(id, market), first),
    series('polymarket_wallet_market_status', labels(id, market), status),
    series('polymarket_wallet_market_last_activity_timestamp_seconds', labels(id, market), activity),
  ];
}
const book = [
  ...event('a', '100 100 120 130 150', '20 20 40 10 0', '120 120 160 140 150', '100+0x4', '2 2 2 2 0', '100 100 500 800 1100'),
  ...event('b', '_ _ _ 30 30', '_ _ _ 0 0', '_ _ _ 30 30', '_ _ _ 720 720', '_ _ _ 0 0', '_ _ _ 1100 1100'),
  ...event('c', '0+0x4', '0 0 0 -5 -15', '0 0 0 -5 -15', '100+0x4', '2+0x4'),
  ...event('d', '0+0x4', '0+0x4', '0+0x4', '100+0x4', '0+0x4'),
  ...event('f', '0+0x4', '0+0x4', '0+0x4', '100+0x4', '2+0x4'),
];
const up = values => series('up', 'job="polymarket-wallet",instance="test-wallet"', values);
const snapshot = series('polymarket_wallet_pnl_snapshot_complete', scope, '1+0x4');
const test = (expr, exp_samples) => ({ expr, eval_time: '20m', exp_samples });
const count = value => [{ labels: '{}', value }];
const scalar = value => [{ labels: '{}', value }];
const row = (id, [total, realized, unrealized, status], market = id) =>
  [['total', total], ['realized', realized], ['unrealized', unrealized], ['status', status], ['impact', Math.abs(total)]]
    .map(([component, value]) => ({ labels: `{${labels(id, market)},component="${component}"}`, value }));
const bookRows = { a: [-10, 30, -40, 0], b: [30, 30, 0, 0], c: [-15, 0, -15, 2], f: [0, 0, 0, 2] };
const rows = ids => ids.flatMap(id => row(id, bookRows[id]));
const cases = [
  ['old closed markets are hidden while current holdings and range results remain', book, [test(query(), rows(['a', 'b', 'c', 'f'])), test(query('> 0'), rows(['b'])), test(query('< 0'), rows(['a', 'c']))]],
  ['wallet P&L is the sum of every market and data runs from the range start to its end', book, [test(walletPnl, scalar(5)), test(dataFrom, scalar(600000)), test(dataTo, scalar(1200000))]],
  ['no sample at the range start counts every market from the first sample inside the range', [
    ...event('n', '0 _ _ 0 0', '0 _ _ 12 20', '0 _ _ 12 20', '100 _ _ 100 100', '2 _ _ 2 2', '100 _ _ 100 100'),
    ...event('p', '_ _ _ 0 0', '_ _ _ 12 20', '_ _ _ 12 20', '_ _ _ 700 700', '_ _ _ 2 2', '_ _ _ 700 700'),
    ...event('q', '_ _ _ _ 0', '_ _ _ _ 20', '_ _ _ _ 20', '_ _ _ _ 1000', '_ _ _ _ 2', '_ _ _ _ 1000'),
  ], [test(query(), [...row('n', [8, 0, 8, 2]), ...row('p', [8, 0, 8, 2]), ...row('q', [20, 0, 20, 2])]), test(walletPnl, scalar(36)), test(dataFrom, scalar(900000))]],
  ['a gap inside the range does not change the result', event('m', '0 0 0 _ 0', '0 0 10 _ 30', '0 0 10 _ 30', '100 100 100 _ 100', '2 2 2 _ 2', '100 100 100 _ 100'), [test(query(), row('m', [20, 0, 20, 2]))]],
  ['a failed last scrape uses the last sample in the range', event('k', '0 0 0 0 stale', '0 0 0 5 stale', '0 0 0 5 stale', '100 100 100 100 stale', '2 2 2 2 stale', '100 100 100 100 stale'), [test(query(), row('k', [5, 0, 5, 2])), test(dataTo, scalar(900000))]],
  ['unknown acquisition time cannot imply a zero baseline', event('e', '_ _ _ 80 80', '_ _ _ 0 0', '_ _ _ 80 80', '_ _ _ 0 0', '_ _ _ 2 2'), [test(query(), row('e', [0, 0, 0, 2]))]],
  ['old closed lifetime profits are not range gains', event('g', '100+0x4', '0+0x4', '100+0x4', '100+0x4', '0+0x4'), [test(query(), [])]],
  ['break-even market opened and closed inside the range remains visible', event('g', '_ _ _ 0 0', '_ _ _ 0 0', '_ _ _ 0 0', '_ _ _ 720 720', '_ _ _ 0 0', '_ _ _ 1100 1100'), [test(`count(${query()})`, count(5)), test(query('> 0'), []), test(query('< 0'), [])]],
  ['closed market P&L corrections remain visible despite old activity time', event('g', '100 100 100 105 110', '0+0x4', '100 100 100 105 110', '100+0x4', '0+0x4'), [test(`count(${query()})`, count(5))]],
  ['a market without samples inside the range is not shown', event('a', '100 100 100 stale _', '0 0 0 stale _', '100 100 100 stale _', '100 100 100 stale _', '0 0 0 stale _'), [test(query(), [])]],
  ['markets in one event keep separate rows', [...event('h', '0+0x4', '0 0 0 5 10', '0 0 0 5 10', '100+0x4', '2+0x4', '100+0x4', 'h1'), ...event('h', '0+0x4', '0 0 0 -2 -3', '0 0 0 -2 -3', '100+0x4', '2+0x4', '100+0x4', 'h2')], [test(query(), [...row('h', [10, 0, 10, 2], 'h1'), ...row('h', [-3, 0, -3, 2], 'h2')])]],
  ['empty wallet has no market rows', [], [test(query(), []), test(walletPnl, [])]],
];
const suite = { evaluation_interval: '5m', tests: cases.map(([name, inputs, checks]) => ({ name, interval: '5m', input_series: [...inputs, up('1+0x4'), snapshot], promql_expr_test: checks })) };
for (const [name, inputs] of [
  ['no scrape history', []],
  ['old exporter without market history', [up('1+0x4')]],
]) {
  suite.tests.push({ name, interval: '5m', input_series: inputs, promql_expr_test: [test(query(), [])] });
}

const temporary = mkdtempSync(join(tmpdir(), 'wallet-pnl-'));
try {
  const file = join(temporary, 'queries.yml');
  writeFileSync(file, JSON.stringify(suite));
  const result = spawnSync('docker', ['run', '--rm', '--entrypoint', 'promtool', '-v', `${file}:/test/queries.yml:ro`, 'prom/prometheus:v3.10.0', 'test', 'rules', '--enable-feature=promql-experimental-functions', '/test/queries.yml'], { stdio: 'inherit' });
  if (result.error) throw result.error;
  process.exitCode = result.status ?? 1;
} finally {
  rmSync(temporary, { recursive: true, force: true });
}
